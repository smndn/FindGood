import XCTest
import Foundation
@testable import FindGoodKit

final class VaultMirrorTests: XCTestCase {
    private var root: URL!
    private var trashedToCleanup: [URL] = []

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("findgood-vault-mirror-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        trashedToCleanup = []
    }

    override func tearDownWithError() throws {
        LibraryStore.shared.forget()
        for url in trashedToCleanup {
            try? FileManager.default.removeItem(at: url)
        }
        if let root {
            try? FileManager.default.removeItem(at: root)
        }
    }

    // MARK: - Helpers

    private func makeLibrary(_ name: String) throws -> Library {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        let library = Library(root: dir)
        try library.label(.broll, name: name)
        return library
    }

    private func makeClip(
        id: String,
        relativePath: String = "MAY-26/BOM-KUL/iPhone/IMG_0001.MOV",
        byteSize: Int64 = 1000,
        duration: Double? = 10,
        quality: Int = 4,
        kind: Kind = .bRoll,
        tags: [String] = [],
        review: ClipRecord.Review.Decision? = nil,
        rating: Int? = nil,
        rev: Int = 1,
        sha256: String? = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        locations: [ClipLocation] = [],
        onlyCopy: Bool = false
    ) -> VaultClipRecord {
        let fixedDate = Date(timeIntervalSince1970: 1_790_000_000)
        var record = ClipRecord(
            id: id,
            source: .init(root: "/master", relativePath: relativePath, byteSize: byteSize, modified: fixedDate)
        )
        if let duration {
            record.media = ClipRecord.Media(durationSeconds: duration, width: 3840, height: 2160)
        }
        record.classification = ClipRecord.Classification(
            tier: .definitely,
            kind: kind,
            confidence: 0.9,
            description: "Test clip \(id)",
            tags: tags,
            facets: [:],
            quality: quality,
            shot: .init(type: "wide", motion: "static", creatorInFrame: false),
            reason: "test",
            model: "test-model",
            effort: nil,
            briefId: "brief-1",
            at: fixedDate
        )
        if let review {
            record.review = ClipRecord.Review(decision: review, at: fixedDate)
        }
        record.rating = rating
        return VaultClipRecord(
            record: record,
            rev: rev,
            sha256: sha256,
            locations: locations,
            onlyCopy: onlyCopy
        )
    }

    private func writeMedia(_ data: Data, to library: Library, relativePath: String) throws -> (URL, String) {
        let url = library.root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        let hash = try MirrorHash.sha256(of: url)
        return (url, hash)
    }

    // MARK: - 1. Journal: torn line & cursor

    func testTornJournalLineIsSkippedAndReportedWithoutBreakingReadsOrAppends() throws {
        let mirror = try makeLibrary("mirror-torn")
        let journal = MirrorJournal(library: mirror, deviceId: "dev_travelmac0000000000000001")

        let e1 = try journal.append(libraryId: "lib_1", clipId: "fg1-a", baseRev: 1, op: .setReview(decision: "keep"))
        let e2 = try journal.append(libraryId: "lib_1", clipId: "fg1-b", baseRev: 2, op: .addTags(["wing", "sunset"]))

        // Simulate a crash mid-write: append half a JSON line with no trailing newline.
        let handle = try FileHandle(forWritingTo: journal.journalURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"seq\":3,\"clipId\":\"fg1-c\",\"op\":{".utf8))
        try handle.close()

        let read = try journal.read()
        XCTAssertEqual(read.entries, [e1, e2])
        XCTAssertEqual(read.tornLines.count, 1)
        XCTAssertEqual(read.tornLines[0].lineNumber, 3)

        // entries(after:) also skips the torn line and reports it.
        var reported: [TornLine] = []
        let after1 = try journal.entries(after: 1) { reported.append($0) }
        XCTAssertEqual(after1, [e2])
        XCTAssertEqual(reported.count, 1)

        // Appending after a crash (with a fresh MirrorJournal instance) isolates the torn line and keeps seq increasing.
        let reopened = MirrorJournal(library: mirror, deviceId: "dev_travelmac0000000000000001")
        let e3 = try reopened.append(libraryId: "lib_1", clipId: "fg1-c", baseRev: 3, op: .setRating(5))
        XCTAssertEqual(e3.seq, 3)

        let afterReopen = try reopened.read()
        XCTAssertEqual(afterReopen.entries, [e1, e2, e3])
        XCTAssertEqual(afterReopen.tornLines.count, 1)

        // Cursor persistence & unacknowledged().
        XCTAssertEqual(try reopened.cursor().acknowledgedSeq, 0)
        try reopened.acknowledge(seq: 2)
        XCTAssertEqual(try reopened.cursor().acknowledgedSeq, 2)
        // Cursor never moves backwards.
        try reopened.acknowledge(seq: 1)
        XCTAssertEqual(try reopened.cursor().acknowledgedSeq, 2)
        let unacked = try reopened.unacknowledged()
        XCTAssertEqual(unacked.entries, [e3])
    }

    // MARK: - 2. Hybrid logical clock monotonicity

    func testHybridLogicalClockIsStrictlyMonotonicEvenWhenWallClockGoesBackwards() throws {
        final class FakeClock: @unchecked Sendable {
            var ms: Int64 = 1_790_000_000_000
        }
        let wall = FakeClock()
        let clock = VaultClock(deviceId: "dev_a", nowMs: { wall.ms })

        let s1 = clock.tick()
        XCTAssertEqual(s1, VaultStamp(ms: 1_790_000_000_000, counter: 0, device: "dev_a"))

        // Wall clock frozen: counter increments.
        let s2 = clock.tick()
        XCTAssertGreaterThan(s2, s1)
        XCTAssertEqual(s2.ms, s1.ms)
        XCTAssertEqual(s2.counter, 1)

        // Wall clock jumps backwards by 1 hour: ms holds steady and counter still increments.
        wall.ms -= 3_600_000
        let s3 = clock.tick()
        XCTAssertGreaterThan(s3, s2)
        XCTAssertEqual(s3.ms, s1.ms)
        XCTAssertEqual(s3.counter, 2)

        // Observe a remote stamp further in the future: clock jumps ahead of it.
        let remoteFuture = VaultStamp(ms: 1_790_000_050_000, counter: 4, device: "dev_b")
        let s4 = clock.observe(remoteFuture)
        XCTAssertGreaterThan(s4, remoteFuture)
        XCTAssertGreaterThan(s4, s3)
        XCTAssertEqual(s4.ms, 1_790_000_050_000)
        XCTAssertEqual(s4.counter, 5)

        // Wall clock catches up beyond remoteFuture: counter resets to 0.
        wall.ms = 1_790_000_100_000
        let s5 = clock.tick()
        XCTAssertGreaterThan(s5, s4)
        XCTAssertEqual(s5.ms, 1_790_000_100_000)
        XCTAssertEqual(s5.counter, 0)

        // Journal persists clock across restarts even if wall clock is behind the last saved stamp.
        let mirror = try makeLibrary("mirror-clock")
        let j1 = MirrorJournal(library: mirror, deviceId: "dev_a", clock: VaultClock(deviceId: "dev_a", nowMs: { 2_000_000 }))
        let first = try j1.append(libraryId: "lib_1", clipId: "fg1-1", baseRev: 1, op: .setRating(4))

        let j2 = MirrorJournal(library: mirror, deviceId: "dev_a", clock: VaultClock(deviceId: "dev_a", nowMs: { 1_000_000 }))
        let second = try j2.append(libraryId: "lib_1", clipId: "fg1-1", baseRev: 1, op: .setRating(5))
        XCTAssertGreaterThan(second.stamp, first.stamp)
        XCTAssertEqual(second.seq, 2)
    }

    // MARK: - 3. Idempotent apply

    func testApplyingSameJournalEntriesTwiceChangesNothing() throws {
        let base = try makeLibrary("base-idempotent")
        let store = FileMirrorRecordStore(library: base)
        let clip = makeClip(id: "fg1-1", tags: ["initial"], review: .keep, rating: 3, rev: 1, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: "hash1", bytes: 1000, verified: Date()),
            ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: "hash1", bytes: 1000, verified: Date())
        ])
        try store.put(clip)

        let applier = JournalApplier(
            library: base,
            store: store,
            masterLocationIds: ["loc_masterzzzzzzzzzzzzzzzzzzzz"],
            deviceLocations: ["dev_m": "loc_mirrorzzzzzzzzzzzzzzzzzzzz"]
        )

        let entries: [JournalEntry] = [
            JournalEntry(seq: 1, stamp: VaultStamp(ms: 1000, counter: 0, device: "dev_m"), libraryId: "lib_1", clipId: "fg1-1", baseRev: 1, op: .addTags(["window"])),
            JournalEntry(seq: 2, stamp: VaultStamp(ms: 1001, counter: 0, device: "dev_m"), libraryId: "lib_1", clipId: "fg1-1", baseRev: 1, op: .setRating(5)),
            JournalEntry(seq: 3, stamp: VaultStamp(ms: 1002, counter: 0, device: "dev_m"), libraryId: "lib_1", clipId: "fg1-1", baseRev: 1, op: .setReview(decision: "reject")), // keep vs reject -> needs a look
            JournalEntry(seq: 4, stamp: VaultStamp(ms: 1003, counter: 0, device: "dev_m"), libraryId: "lib_1", clipId: "fg1-1", baseRev: 1, op: .requestDelete(reason: "duplicate"))
        ]

        let first = try applier.apply(entries: entries, from: "dev_m")
        XCTAssertEqual(first.acknowledgedSeq, 4)
        XCTAssertEqual(first.applied, [1, 2, 4])
        XCTAssertEqual(first.needsALook.count, 1)
        XCTAssertEqual(first.pendingDeletes.count, 1)
        let afterFirst = try store.get(clipId: "fg1-1")
        let needsAfterFirst = try applier.loadNeedsALook()
        let deletesAfterFirst = try applier.loadPendingDeletes()

        // Apply the exact same batch again.
        let second = try applier.apply(entries: entries, from: "dev_m")
        XCTAssertEqual(second.acknowledgedSeq, 4)
        XCTAssertEqual(second.applied, [])
        XCTAssertEqual(second.skippedDuplicates, [1, 2, 3, 4])
        XCTAssertEqual(second.needsALook, [])
        XCTAssertEqual(second.pendingDeletes, [])
        XCTAssertEqual(second.refused, [])

        XCTAssertEqual(try store.get(clipId: "fg1-1"), afterFirst)
        XCTAssertEqual(try applier.loadNeedsALook(), needsAfterFirst)
        XCTAssertEqual(try applier.loadPendingDeletes(), deletesAfterFirst)
    }

    // MARK: - 4. Tag add/remove race

    func testTagAddRemoveRaceOnlyRemovesTagsThatExistedWhenRemovalWasMade() throws {
        // Order A: add(t=200) arrives before remove(t=150) -> tag MUST stay.
        let baseA = try makeLibrary("base-tags-a")
        let storeA = FileMirrorRecordStore(library: baseA)
        try storeA.put(makeClip(id: "fg1-tag", tags: ["old"], rev: 1))
        let applierA = JournalApplier(library: baseA, store: storeA)

        let addLater = JournalEntry(
            seq: 1, stamp: VaultStamp(ms: 200, counter: 0, device: "dev_a"),
            libraryId: "lib_1", clipId: "fg1-tag", baseRev: 1, op: .addTags(["sunset", "wing"])
        )
        let removeEarlier = JournalEntry(
            seq: 1, stamp: VaultStamp(ms: 150, counter: 0, device: "dev_b"),
            libraryId: "lib_1", clipId: "fg1-tag", baseRev: 1, op: .removeTags(["sunset", "old"])
        )

        _ = try applierA.apply(entries: [addLater], from: "dev_a")
        _ = try applierA.apply(entries: [removeEarlier], from: "dev_b")
        let tagsOrderA = try storeA.get(clipId: "fg1-tag")?.effectiveTags ?? []
        XCTAssertTrue(tagsOrderA.contains("sunset"), "Removal stamped before add must not remove the tag")
        XCTAssertTrue(tagsOrderA.contains("wing"))
        XCTAssertFalse(tagsOrderA.contains("old"), "Pre-existing tag must be removed")

        // Order B: remove(t=150) arrives before add(t=200) -> identical converged result!
        let baseB = try makeLibrary("base-tags-b")
        let storeB = FileMirrorRecordStore(library: baseB)
        try storeB.put(makeClip(id: "fg1-tag", tags: ["old"], rev: 1))
        let applierB = JournalApplier(library: baseB, store: storeB)

        _ = try applierB.apply(entries: [removeEarlier], from: "dev_b")
        _ = try applierB.apply(entries: [addLater], from: "dev_a")
        let tagsOrderB = try storeB.get(clipId: "fg1-tag")?.effectiveTags ?? []
        XCTAssertEqual(Set(tagsOrderA), Set(tagsOrderB))

        // Removal stamped AFTER add, by a mirror that has seen the add (synced since), DOES remove the tag. (One that
        // hasn't seen it can't: a removal only removes what it saw, VaultMirrorSafetyTests.testH9….)
        let seenRev = try XCTUnwrap(try storeA.get(clipId: "fg1-tag")).rev
        let removeAfter = JournalEntry(
            seq: 2, stamp: VaultStamp(ms: 300, counter: 0, device: "dev_b"),
            libraryId: "lib_1", clipId: "fg1-tag", baseRev: seenRev, op: .removeTags(["sunset"])
        )
        _ = try applierA.apply(entries: [removeAfter], from: "dev_b")
        let tagsAfter = try storeA.get(clipId: "fg1-tag")?.effectiveTags ?? []
        XCTAssertFalse(tagsAfter.contains("sunset"))
        XCTAssertTrue(tagsAfter.contains("wing"))
    }

    // MARK: - 5. Review & rating conflicts -> Needs a look

    func testKeepVsRejectAndConcurrentBaseChangesGoToNeedsALook() throws {
        let base = try makeLibrary("base-conflicts")
        let store = FileMirrorRecordStore(library: base)
        try store.put(makeClip(id: "fg1-kvr", review: .keep, rating: 3, rev: 1))
        try store.put(makeClip(id: "fg1-rat", review: nil, rating: 2, rev: 1))
        let applier = JournalApplier(library: base, store: store)

        // 1. Keep vs reject always goes to Needs a look (never overwrites master).
        let rejectEntry = JournalEntry(
            seq: 1, stamp: VaultStamp(ms: 5000, counter: 0, device: "dev_m"),
            libraryId: "lib_1", clipId: "fg1-kvr", baseRev: 1, op: .setReview(decision: "reject")
        )
        let r1 = try applier.apply(entries: [rejectEntry], from: "dev_m")
        XCTAssertEqual(r1.needsALook.count, 1)
        XCTAssertEqual(r1.needsALook[0].field, .review)
        XCTAssertEqual(r1.needsALook[0].masterValue, "keep")
        XCTAssertEqual(r1.needsALook[0].mirrorValue, "reject")
        XCTAssertEqual(try store.get(clipId: "fg1-kvr")?.record.review?.decision, .keep)
        XCTAssertTrue(FileManager.default.fileExists(atPath: base.workspace.appendingPathComponent("needs-a-look.json").path))

        // 2. Master changes rating after baseRev=1 -> mirror's change against baseRev=1 goes to Needs a look.
        try applier.recordMasterRating(clipId: "fg1-rat", rating: 4, stamp: VaultStamp(ms: 2000, counter: 0, device: "dev_base"))
        let ratingConflict = JournalEntry(
            seq: 2, stamp: VaultStamp(ms: 6000, counter: 0, device: "dev_m"),
            libraryId: "lib_1", clipId: "fg1-rat", baseRev: 1, op: .setRating(5)
        )
        let r2 = try applier.apply(entries: [ratingConflict], from: "dev_m")
        XCTAssertEqual(r2.needsALook.count, 1)
        XCTAssertEqual(r2.needsALook[0].field, .rating)
        XCTAssertEqual(r2.needsALook[0].masterValue, "4")
        XCTAssertEqual(r2.needsALook[0].mirrorValue, "5")
        XCTAssertEqual(try store.get(clipId: "fg1-rat")?.record.rating, 4)

        // 3. When master did NOT change after baseRev and not keep-vs-reject, latest stamp wins.
        let currentRev = try XCTUnwrap(try store.get(clipId: "fg1-rat")?.rev)
        let cleanReview = JournalEntry(
            seq: 3, stamp: VaultStamp(ms: 7000, counter: 0, device: "dev_m"),
            libraryId: "lib_1", clipId: "fg1-rat", baseRev: currentRev, op: .setReview(decision: "keep")
        )
        let cleanRating = JournalEntry(
            seq: 4, stamp: VaultStamp(ms: 7001, counter: 0, device: "dev_m"),
            libraryId: "lib_1", clipId: "fg1-rat", baseRev: currentRev, op: .setRating(5)
        )
        let r3 = try applier.apply(entries: [cleanReview, cleanRating], from: "dev_m")
        XCTAssertEqual(r3.needsALook.count, 0)
        XCTAssertEqual(try store.get(clipId: "fg1-rat")?.record.review?.decision, .keep)
        XCTAssertEqual(try store.get(clipId: "fg1-rat")?.record.rating, 5)

        // 4. Resolving a Needs a look item persists the chosen value and removes it from the list.
        let nalId = r1.needsALook[0].id
        try applier.resolveNeedsALook(id: nalId, keepMirror: true, at: VaultStamp(ms: 8000, counter: 0, device: "dev_base"))
        XCTAssertEqual(try store.get(clipId: "fg1-kvr")?.record.review?.decision, .reject)
        XCTAssertEqual(try applier.loadNeedsALook().count, 1) // only the rating conflict remains
    }

    // MARK: - 6. Evict refused when only copy; addClip & requestDelete

    func testEvictRefusedWhenOnlyCopyAndAllowedWhenAnotherVerifiedCopyMatchesSha256() throws {
        let base = try makeLibrary("base-evict")
        let store = FileMirrorRecordStore(library: base)
        let hash = String(repeating: "a", count: 64)
        let wrongHash = String(repeating: "b", count: 64)

        // Only copy on mirror (unverified master or no master).
        try store.put(makeClip(id: "fg1-only", sha256: hash, locations: [
            ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 500, verified: Date())
        ], onlyCopy: true))

        // Master present but unverified -> still refused!
        try store.put(makeClip(id: "fg1-unverified", sha256: hash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 500, verified: nil),
            ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 500, verified: Date())
        ]))

        // Master verified with DIFFERENT sha256 -> still refused!
        try store.put(makeClip(id: "fg1-mismatch", sha256: hash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: wrongHash, bytes: 500, verified: Date()),
            ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 500, verified: Date())
        ]))

        // Master verified with MATCHING sha256 -> allowed!
        try store.put(makeClip(id: "fg1-safe", sha256: hash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 500, verified: Date()),
            ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 500, verified: Date())
        ]))

        let applier = JournalApplier(library: base, store: store, masterLocationIds: ["loc_masterzzzzzzzzzzzzzzzzzzzz"])
        let res = try applier.apply(entries: [
            JournalEntry(seq: 1, stamp: VaultStamp(ms: 100, counter: 0, device: "dev_m"), libraryId: "lib_1", clipId: "fg1-only", baseRev: 1, op: .evictLocal(locationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz")),
            JournalEntry(seq: 2, stamp: VaultStamp(ms: 101, counter: 0, device: "dev_m"), libraryId: "lib_1", clipId: "fg1-unverified", baseRev: 1, op: .evictLocal(locationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz")),
            JournalEntry(seq: 3, stamp: VaultStamp(ms: 102, counter: 0, device: "dev_m"), libraryId: "lib_1", clipId: "fg1-mismatch", baseRev: 1, op: .evictLocal(locationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz")),
            JournalEntry(seq: 4, stamp: VaultStamp(ms: 103, counter: 0, device: "dev_m"), libraryId: "lib_1", clipId: "fg1-safe", baseRev: 1, op: .evictLocal(locationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz"))
        ], from: "dev_m", mirrorLocationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz")

        XCTAssertEqual(res.refused.map(\.clipId), ["fg1-only", "fg1-unverified", "fg1-mismatch"])
        XCTAssertEqual(res.applied, [4])

        // Refused clips still keep their mirror location; safe clip lost only the mirror location.
        XCTAssertTrue(try store.get(clipId: "fg1-only")!.locations.contains(where: { $0.at == "loc_mirrorzzzzzzzzzzzzzzzzzzzz" }))
        XCTAssertTrue(try store.get(clipId: "fg1-unverified")!.locations.contains(where: { $0.at == "loc_mirrorzzzzzzzzzzzzzzzzzzzz" }))
        XCTAssertTrue(try store.get(clipId: "fg1-mismatch")!.locations.contains(where: { $0.at == "loc_mirrorzzzzzzzzzzzzzzzzzzzz" }))
        let safeLocs = try store.get(clipId: "fg1-safe")!.locations
        XCTAssertEqual(safeLocs.map(\.at), ["loc_masterzzzzzzzzzzzzzzzzzzzz"])

        // addClip marks onlyCopy until markArrived adds the verified master location.
        let fixedDate = Date(timeIntervalSince1970: 1_790_000_000)
        let roadLoc = ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", path: "JUN-26/SYD/IMG_99.MOV", role: .original, sha256: hash, bytes: 999, verified: fixedDate)
        _ = try applier.apply(entries: [
            JournalEntry(seq: 5, stamp: VaultStamp(ms: 104, counter: 0, device: "dev_m"), libraryId: "lib_1", clipId: "fg1-road", baseRev: nil, op: .addClip(roadLoc)),
            JournalEntry(seq: 6, stamp: VaultStamp(ms: 105, counter: 0, device: "dev_m"), libraryId: "lib_1", clipId: "fg1-safe", baseRev: 1, op: .requestDelete(reason: "blurry"))
        ], from: "dev_m", mirrorLocationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz")

        let road = try XCTUnwrap(try store.get(clipId: "fg1-road"))
        XCTAssertTrue(road.onlyCopy)
        XCTAssertEqual(road.locations, [roadLoc])

        // Arrival receipt clears onlyCopy.
        let masterLoc = ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", path: "JUN-26/SYD/IMG_99.MOV", role: .original, sha256: hash, bytes: 999, verified: Date())
        try applier.markArrived(clipId: "fg1-road", masterLocation: masterLoc)
        XCTAssertFalse(try XCTUnwrap(try store.get(clipId: "fg1-road")).onlyCopy)

        // requestDelete queued in pending-deletes.json and never deleted the clip.
        XCTAssertNotNil(try store.get(clipId: "fg1-safe"))
        let deletes = try applier.loadPendingDeletes()
        XCTAssertEqual(deletes.count, 1)
        XCTAssertEqual(deletes[0].clipId, "fg1-safe")
        XCTAssertEqual(deletes[0].reason, "blurry")
    }

    // MARK: - 7. Rename only touches the mirror path

    func testRenameLocalOnlyUpdatesMirrorLocationPath() throws {
        let base = try makeLibrary("base-rename")
        let store = FileMirrorRecordStore(library: base)
        let originalRel = "MAY-26/BOM-KUL/iPhone/IMG_0001.MOV"
        var clip = makeClip(id: "fg1-ren", relativePath: originalRel, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", path: nil, role: .original, sha256: "h1", bytes: 1000, verified: Date()),
            ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", path: originalRel, role: .original, sha256: "h1", bytes: 1000, verified: Date())
        ])
        clip.record.library = ClipRecord.LibraryCopy(relativePath: originalRel, copiedAt: Date(timeIntervalSince1970: 1_790_000_000))
        try store.put(clip)

        let applier = JournalApplier(
            library: base,
            store: store,
            masterLocationIds: ["loc_masterzzzzzzzzzzzzzzzzzzzz"],
            deviceLocations: ["dev_m": "loc_mirrorzzzzzzzzzzzzzzzzzzzz"]
        )

        let renamedRel = "MAY-26/BOM-KUL/iPhone/WING_TAKEOFF.MOV"
        let res = try applier.apply(entries: [
            JournalEntry(
                seq: 1, stamp: VaultStamp(ms: 1000, counter: 0, device: "dev_m"),
                libraryId: "lib_1", clipId: "fg1-ren", baseRev: 1,
                op: .renameLocal(from: originalRel, to: renamedRel)
            )
        ], from: "dev_m")

        XCTAssertEqual(res.applied, [1])
        XCTAssertTrue(res.refused.isEmpty)

        let updated = try XCTUnwrap(try store.get(clipId: "fg1-ren"))
        XCTAssertEqual(updated.record.source.relativePath, originalRel, "source.relativePath must not change")
        XCTAssertEqual(updated.record.library?.relativePath, originalRel, "master library copy path must not change")
        let masterLoc = updated.locations.first(where: { $0.at == "loc_masterzzzzzzzzzzzzzzzzzzzz" })
        let mirrorLoc = updated.locations.first(where: { $0.at == "loc_mirrorzzzzzzzzzzzzzzzzzzzz" })
        XCTAssertNil(masterLoc?.path, "master location path must not change")
        XCTAssertEqual(mirrorLoc?.path, renamedRel, "only the mirror location path should change")
    }

    // MARK: - 8. MirrorSync + DirectTransport + write-if-changed sidecars

    func testMirrorSyncUpdatesCatalogueAndWritesSidecarsOnlyForHeldFilesWhenChanged() async throws {
        let master = try makeLibrary("master-sync")
        let mirror = try makeLibrary("mirror-sync")

        let heldPath = "MAY-26/BOM-KUL/iPhone/HELD.MOV"
        let remoteOnlyPath = "MAY-26/BOM-KUL/iPhone/NOT_HELD.MOV"
        let (_, heldHash) = try writeMedia(Data("held-bytes".utf8), to: mirror, relativePath: heldPath)

        let masterStore = FileMirrorRecordStore(library: master)
        let heldClip = makeClip(id: "fg1-held", relativePath: heldPath, tags: ["wing"], review: .keep, rev: 1, sha256: heldHash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: heldHash, bytes: 10, verified: Date()),
            ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: heldHash, bytes: 10, verified: Date())
        ])
        let remoteClip = makeClip(id: "fg1-remote", relativePath: remoteOnlyPath, tags: ["cabin"], review: .keep, rev: 2, sha256: "bbbb", locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: "bbbb", bytes: 20, verified: Date())
        ])
        try masterStore.put(heldClip)
        try masterStore.put(remoteClip)

        let transport = DirectTransport(
            masterLibrary: master,
            masterStore: masterStore,
            masterLocationIds: ["loc_masterzzzzzzzzzzzzzzzzzzzz"],
            deviceLocations: ["dev_m": "loc_mirrorzzzzzzzzzzzzzzzzzzzz"]
        )

        let sync = MirrorSync(
            mirrorLibrary: mirror,
            libraryId: "lib_1",
            locationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz",
            deviceId: "dev_m"
        )
        try sync.stateStore.save(MirrorState(
            libraryId: "lib_1",
            locationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz",
            deviceId: "dev_m",
            lastBaseRev: 0,
            heldClips: [
                "fg1-held": HeldClip(clipId: "fg1-held", relativePath: heldPath, sha256: heldHash, bytes: 10, onlyCopy: true)
            ]
        ))

        // Record a mirror edit before syncing.
        try sync.journal.append(libraryId: "lib_1", clipId: "fg1-held", baseRev: 1, op: .addTags(["window"]))

        let report1 = try await sync.sync(using: transport)
        XCTAssertEqual(report1.pushedCount, 1)
        XCTAssertEqual(try sync.journal.cursor().acknowledgedSeq, 1)
        XCTAssertEqual(report1.pullResult.catalogUpdated, 2)
        XCTAssertEqual(report1.pullResult.sidecarsWritten, 1)
        XCTAssertEqual(report1.pullResult.sidecarsUnchanged, 0)

        // Catalogue has BOTH clips; sidecar exists ONLY for the held clip!
        XCTAssertNotNil(try sync.mirrorStore.get(clipId: "fg1-held"))
        XCTAssertNotNil(try sync.mirrorStore.get(clipId: "fg1-remote"))
        let heldSidecarURL = mirror.root.appendingPathComponent(heldPath + ".findgood.json")
        let remoteSidecarURL = mirror.root.appendingPathComponent(remoteOnlyPath + ".findgood.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: heldSidecarURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: remoteSidecarURL.path), "Must not write sidecar for clip not held on mirror")

        // Verify sidecar contains sha256 and the merged tag, and NOT locations/rev.
        let sidecarText = try String(contentsOf: heldSidecarURL, encoding: .utf8)
        XCTAssertTrue(sidecarText.contains(heldHash))
        XCTAssertTrue(sidecarText.contains("window"))
        XCTAssertFalse(sidecarText.contains("\"locations\""))

        // State cleared onlyCopy because base confirmed master has verified original with matching sha256.
        let stateAfter = try sync.stateStore.load()
        XCTAssertEqual(stateAfter.heldClips["fg1-held"]?.onlyCopy, false)

        // Simulate a base verify pass that bumps rev and updates only location.verified (no ClipRecord change).
        let oldMtime = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: oldMtime], ofItemAtPath: heldSidecarURL.path)

        var verifiedUpdate = try XCTUnwrap(try masterStore.get(clipId: "fg1-held"))
        verifiedUpdate.locations[0].verified = Date().addingTimeInterval(60)
        verifiedUpdate.rev = try masterStore.nextRev()
        try masterStore.put(verifiedUpdate)

        let report2 = try await sync.sync(using: transport)
        XCTAssertEqual(report2.pullResult.catalogUpdated, 1)
        XCTAssertEqual(report2.pullResult.sidecarsWritten, 0, "Sidecar must not be rewritten when bytes did not change")
        XCTAssertEqual(report2.pullResult.sidecarsUnchanged, 1)
        let newMtime = try FileManager.default.attributesOfItem(atPath: heldSidecarURL.path)[.modificationDate] as? Date
        XCTAssertEqual(newMtime, oldMtime, "Unchanged sidecar mtime must stay untouched so CutGood is not woken")

        // RemoteTransport stub reports clear error when unwired.
        let stub = RemoteTransport(baseURL: URL(string: "http://127.0.0.1:7788")!, libraryId: "lib_1")
        do {
            _ = try await stub.fetchChanges(since: 0)
            XCTFail("Expected stub error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("/v1/changes"))
        }
    }

    // MARK: - 9. Planner respects budget, value ordering, filters, and only-copy

    func testPlannerRespectsBudgetOrderingAndNeverEvictsOnlyCopy() throws {
        let hash = String(repeating: "c", count: 64)
        let masterAndMirror = [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 400, verified: Date()),
            ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 400, verified: Date())
        ]
        let masterOnly = [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 400, verified: Date())
        ]
        let mirrorOnly = [
            ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 300, verified: Date())
        ]

        // 1. Only-copy clip on mirror from ANOTHER trip: does NOT match rule, MUST stay protected and count toward budget (300 bytes).
        let onlyCopyClip = makeClip(
            id: "fg1-only-copy", relativePath: "JAN-26/OTHER/IMG_1.MOV",
            byteSize: 300, duration: 5, quality: 1, review: nil, sha256: hash,
            locations: mirrorOnly, onlyCopy: true
        )
        // 2. Evictable clip on mirror from another trip (has verified master copy) -> MUST be planned for eviction.
        let unwantedHeld = makeClip(
            id: "fg1-unwanted", relativePath: "JAN-26/OTHER/IMG_2.MOV",
            byteSize: 400, duration: 5, quality: 5, review: .keep, sha256: hash,
            locations: masterAndMirror
        )
        // 3. Best value candidate: kept, quality 5, short (4s), 400 bytes -> fits (300 + 400 = 700 <= 1000).
        let bestShort = makeClip(
            id: "fg1-best-short", relativePath: "MAY-26/BOM-KUL/IMG_3.MOV",
            byteSize: 400, duration: 4, quality: 5, review: .keep, sha256: hash,
            locations: masterOnly
        )
        // 4. Same kept + quality 5, longer (20s), 300 bytes -> fits second (700 + 300 = 1000 <= 1000).
        let bestLong = makeClip(
            id: "fg1-best-long", relativePath: "MAY-26/BOM-KUL/IMG_4.MOV",
            byteSize: 300, duration: 20, quality: 5, review: .keep, sha256: hash,
            locations: masterOnly
        )
        // 5. Lower quality (3), 200 bytes -> exceeds 1000 budget, left out.
        let lowerQuality = makeClip(
            id: "fg1-low-q", relativePath: "MAY-26/BOM-KUL/IMG_5.MOV",
            byteSize: 200, duration: 2, quality: 3, review: .keep, sha256: hash,
            locations: masterOnly
        )
        // 6. Timelapse excluded by rule.includeTimelapses = false.
        let timelapse = makeClip(
            id: "fg1-tl", relativePath: "MAY-26/BOM-KUL/IMG_6.MOV",
            byteSize: 100, duration: 3, quality: 5, kind: .timelapse, review: .keep, sha256: hash,
            locations: masterOnly
        )
        // 7. Excluded by caller filter.
        let filteredOut = makeClip(
            id: "fg1-talk", relativePath: "MAY-26/BOM-KUL/IMG_7.MOV",
            byteSize: 100, duration: 2, quality: 5, kind: .talkingToCamera, review: .keep, sha256: hash,
            locations: masterOnly
        )

        let rule = MirrorRule(
            libraryId: "lib_1",
            query: "",
            trips: ["MAY-26 / BOM-KUL"],
            includeTimelapses: false,
            budgetBytes: 1000
        )

        let planner = MirrorPlanner()
        let plan = planner.plan(
            rule: rule,
            records: [onlyCopyClip, unwantedHeld, bestLong, lowerQuality, bestShort, timelapse, filteredOut],
            mirrorLocationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz",
            filter: { $0.classification?.kind != .talkingToCamera }
        )

        XCTAssertEqual(plan.protectedOnlyCopy.map(\.id), ["fg1-only-copy"])
        XCTAssertFalse(plan.toEvict.contains(where: { $0.id == "fg1-only-copy" }), "Only-copy clip must never be planned for eviction")
        XCTAssertEqual(plan.toEvict.map(\.id), ["fg1-unwanted"])
        XCTAssertEqual(plan.toAdd.map(\.id), ["fg1-best-short", "fg1-best-long"])
        XCTAssertEqual(plan.plannedBytes, 1000)
        XCTAssertEqual(plan.bytesToAdd, 700)
        XCTAssertEqual(plan.bytesToEvict, 400)
    }

    // MARK: - 10. Filler catches corrupted copy (flip a byte) & leaves nothing half-copied

    func testFillerCatchesCorruptedCopyAndLeavesNothingHalfCopied() async throws {
        let master = try makeLibrary("master-corrupt")
        let mirror = try makeLibrary("mirror-corrupt")
        let rel = "MAY-26/BOM-KUL/iPhone/CLIP.MOV"
        let payload = Data(repeating: 0x42, count: 32_768)
        let (_, sourceHash) = try writeMedia(payload, to: master, relativePath: rel)

        let clip = makeClip(id: "fg1-corrupt", relativePath: rel, byteSize: Int64(payload.count), review: .keep, sha256: sourceHash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: sourceHash, bytes: Int64(payload.count), verified: Date())
        ])

        let filler = MirrorFiller(mirrorLibrary: mirror, mirrorLocationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", chunkSize: 4096)
        // Flip one byte in the .partial file after F_FULLFSYNC and before read-back SHA-256 verification.
        filler.beforeVerifyPartial = { partialURL in
            let handle = try FileHandle(forUpdating: partialURL)
            defer { try? handle.close() }
            try handle.seek(toOffset: 1024)
            try handle.write(contentsOf: Data([0xFF]))
        }

        let plan = MirrorPlan(toAdd: [clip])
        let result = try await filler.execute(plan: plan, sources: ["loc_masterzzzzzzzzzzzzzzzzzzzz": master.root], libraryId: "lib_1", deviceId: "dev_m")

        XCTAssertEqual(result.copied, [])
        XCTAssertEqual(result.failed.count, 1)
        XCTAssertTrue(result.failed[0].reason.localizedCaseInsensitiveContains("SHA-256"))

        let destURL = mirror.root.appendingPathComponent(rel)
        let partialURL = destURL.deletingLastPathComponent().appendingPathComponent(".\(destURL.lastPathComponent).partial")
        let sidecarURL = mirror.root.appendingPathComponent(rel + ".findgood.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destURL.path), "Corrupted file must not appear at destination")
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialURL.path), "Corrupted .partial must be removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecarURL.path), "Sidecar must not be written on failed copy")
        XCTAssertNil(try filler.stateStore.load().heldClips["fg1-corrupt"])
    }

    // MARK: - 11. Filler cancel mid-copy leaves no visible partial

    func testFillerCancelMidCopyLeavesNoVisibleFileOrPartial() async throws {
        let master = try makeLibrary("master-cancel")
        let mirror = try makeLibrary("mirror-cancel")
        let rel = "MAY-26/BOM-KUL/iPhone/BIG.MOV"
        let payload = Data((0..<131_072).map { UInt8($0 & 0xFF) }) // 128 KB
        let (_, sourceHash) = try writeMedia(payload, to: master, relativePath: rel)

        let clip = makeClip(id: "fg1-big", relativePath: rel, byteSize: Int64(payload.count), review: .keep, sha256: sourceHash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: sourceHash, bytes: Int64(payload.count), verified: Date())
        ])

        let filler = MirrorFiller(mirrorLibrary: mirror, mirrorLocationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", chunkSize: 4096)
        let plan = MirrorPlan(toAdd: [clip])

        final class Box: @unchecked Sendable {
            var task: Task<FillResult, Error>?
            var sawProgress = false
        }
        let box = Box()

        let task = Task<FillResult, Error> {
            try await filler.execute(plan: plan, sources: ["loc_masterzzzzzzzzzzzzzzzzzzzz": master.root], libraryId: "lib_1", deviceId: "dev_m") { event in
                if case .copyProgress = event {
                    box.sawProgress = true
                    box.task?.cancel()
                }
            }
        }
        box.task = task

        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }

        XCTAssertTrue(box.sawProgress, "Should have started copying before cancelling")
        let destURL = mirror.root.appendingPathComponent(rel)
        let parentDir = destURL.deletingLastPathComponent()
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: parentDir.path)) ?? []
        XCTAssertTrue(contents.isEmpty, "No visible file, sidecar, or leftover .partial should remain after cancel; found: \(contents)")
    }

    // MARK: - 12. Filler clean copy, never overwrite different file, and safe trashItem eviction

    func testFillerCleanCopyRefusesOverwriteAndEvictsViaTrashItemOnlyWhenVerifiedElsewhere() async throws {
        let master = try makeLibrary("master-fill")
        let mirror = try makeLibrary("mirror-fill")
        let rel = "MAY-26/BOM-KUL/iPhone/GOOD.MOV"
        let payload = Data("clean verified footage bytes".utf8)
        let (_, sourceHash) = try writeMedia(payload, to: master, relativePath: rel)

        let clip = makeClip(id: "fg1-good", relativePath: rel, byteSize: Int64(payload.count), review: .keep, sha256: sourceHash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: sourceHash, bytes: Int64(payload.count), verified: Date())
        ])

        let filler = MirrorFiller(mirrorLibrary: mirror, mirrorLocationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz")
        let fillRes = try await filler.execute(plan: MirrorPlan(toAdd: [clip]), sources: ["loc_masterzzzzzzzzzzzzzzzzzzzz": master.root], libraryId: "lib_1", deviceId: "dev_m")
        XCTAssertEqual(fillRes.copied, ["fg1-good"])

        let destURL = mirror.root.appendingPathComponent(rel)
        let sidecarURL = mirror.root.appendingPathComponent(rel + ".findgood.json")
        XCTAssertEqual(try Data(contentsOf: destURL), payload)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecarURL.path))
        XCTAssertEqual(try filler.stateStore.load().heldClips["fg1-good"]?.sha256, sourceHash)

        // Never overwrite a different file already at destination.
        let conflictRel = "MAY-26/BOM-KUL/iPhone/EXISTING.MOV"
        let existingBytes = Data("do not touch me".utf8)
        let (existingURL, _) = try writeMedia(existingBytes, to: mirror, relativePath: conflictRel)
        let (_, otherHash) = try writeMedia(Data("different source bytes".utf8), to: master, relativePath: conflictRel)
        let conflictClip = makeClip(id: "fg1-conflict", relativePath: conflictRel, byteSize: 22, review: .keep, sha256: otherHash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: otherHash, bytes: 22, verified: Date())
        ])
        let conflictRes = try await filler.execute(plan: MirrorPlan(toAdd: [conflictClip]), sources: ["loc_masterzzzzzzzzzzzzzzzzzzzz": master.root])
        XCTAssertEqual(conflictRes.failed.count, 1)
        XCTAssertEqual(try Data(contentsOf: existingURL), existingBytes, "Existing different file must never be overwritten")

        // Eviction refused when only copy.
        let onlyCopyVersion = makeClip(id: "fg1-good", relativePath: rel, byteSize: Int64(payload.count), review: .keep, sha256: sourceHash, locations: [
            ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: sourceHash, bytes: Int64(payload.count), verified: Date())
        ], onlyCopy: true)
        let refusedEvict = try filler.evict(clip: onlyCopyVersion)
        if case .refused = refusedEvict {
            // Expected
        } else {
            XCTFail("Expected eviction to be refused when only copy")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: destURL.path), "Only-copy media must remain on disk")

        // Eviction succeeds via FileManager.trashItem when another verified copy matches SHA-256.
        let safeVersion = makeClip(id: "fg1-good", relativePath: rel, byteSize: Int64(payload.count), review: .keep, sha256: sourceHash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: sourceHash, bytes: Int64(payload.count), verified: Date()),
            ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: sourceHash, bytes: Int64(payload.count), verified: Date())
        ])
        let evicted = try filler.evict(clip: safeVersion)
        if case .evicted(let trashed) = evicted {
            trashedToCleanup.append(contentsOf: trashed)
            XCTAssertFalse(trashed.isEmpty, "Eviction must move media to Trash")
            for url in trashed {
                XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Trashed file should exist in Trash")
            }
        } else {
            XCTFail("Expected safe eviction to succeed")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecarURL.path))
        XCTAssertNil(try filler.stateStore.load().heldClips["fg1-good"])
    }
}
