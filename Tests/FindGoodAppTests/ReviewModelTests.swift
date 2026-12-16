import XCTest
@testable import FindGoodKit
@testable import FindGoodApp

@MainActor
final class ReviewModelTests: XCTestCase {
    override func setUp() {
        super.setUp()
        let defaults = UserDefaults.standard
        let library = defaults.object(forKey: "library"), overlay = defaults.object(forKey: "overlay")
        addTeardownBlock {
            defaults.set(library, forKey: "library")
            defaults.set(overlay, forKey: "overlay")
        }
    }

    private func fixture() throws -> (Library, ClipRecord) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        try library.prepare()
        var record = ClipRecord(id: "clip", source: .init(root: root.path, relativePath: "clip.mov", byteSize: 100, modified: Date()))
        record.classification = .init(tier: .definitely, kind: .bRoll, confidence: 1, description: "before", tags: [], facets: [:], quality: 4, shot: .init(type: "wide", motion: "static", creatorInFrame: false), reason: "", model: "m", effort: nil, briefId: "b", at: Date())
        try library.save(record)
        return (library, record)
    }

    private func wait(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for model publication")
    }

    func testRapidReviewWritesPreserveLatestDecisionAndNewerClassification() async throws {
        let (library, _) = try fixture()
        let model = ReviewModel(startup: false)
        model.libraryURL = library.root
        try await wait { model.loading == nil && model.records.count == 1 }
        var current = try XCTUnwrap(library.record("clip"))
        current.classification?.description = "new classification on disk"
        try library.save(current)
        model.setReview(.keep, for: "clip")
        model.setReview(.reject, for: "clip")
        model.flushReviewWrites()
        try await wait { model.records.first?.review?.decision == .reject }
        XCTAssertEqual(try library.record("clip")?.review?.decision, .reject)
        XCTAssertEqual(try library.record("clip")?.classification?.description, "new classification on disk")
    }

    func testReviewWriteRespectsOtherProcessOwnership() async throws {
        let (library, _) = try fixture()
        let model = ReviewModel(startup: false)
        model.libraryURL = library.root
        try await wait { model.loading == nil && model.records.count == 1 }
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/bin/sleep")
        holder.arguments = ["30"]
        try holder.run()
        defer { if holder.isRunning { holder.terminate() }; holder.waitUntilExit() }
        let owner = RunLock.Holder(pid: holder.processIdentifier, what: "external classification", since: Date())
        try FileIO.encoder.encode(owner).write(to: RunLock.url(library))
        model.setReview(.keep, for: "clip")
        try await wait { model.alert != nil }
        XCTAssertNil(model.records.first?.review)
        XCTAssertNil(try library.record("clip")?.review)
    }

    func testReloadWaitsForAcceptedReviewWrites() async throws {
        let (library, _) = try fixture()
        let model = ReviewModel(startup: false)
        model.libraryURL = library.root
        try await wait { model.loading == nil && model.records.count == 1 }
        model.setReview(.keep, for: "clip")
        model.reload()
        try await wait { model.loading == nil }
        XCTAssertEqual(model.records.first?.review?.decision, .keep)
    }

    func testFailedReviewDoesNotAppearSaved() async throws {
        let (library, _) = try fixture()
        let model = ReviewModel(startup: false)
        model.libraryURL = library.root
        try await wait { model.loading == nil && model.records.count == 1 }
        // A malformed current record forces the ordered write's fresh read to fail.
        try Data("invalid json".utf8).write(to: library.recordURL("clip"))
        model.setReview(.keep, for: "clip")
        try await wait { model.alert != nil }
        XCTAssertNil(model.records.first?.review)
    }

    func testBulkReviewReconcilesSuccessfulWritesAndKeepsFailedClipUndecided() async throws {
        let (library, record) = try fixture()
        var broken = record
        broken.id = "broken"
        try library.save(broken)
        let model = ReviewModel(startup: false)
        model.libraryURL = library.root
        try await wait { model.loading == nil && model.records.count == 2 }
        try Data("invalid json".utf8).write(to: library.recordURL("broken"))
        model.acceptSuggestions(for: ["clip", "broken"])
        try await wait { model.alert != nil }
        XCTAssertEqual(model.records.first { $0.id == "clip" }?.review?.decision, .keep)
        XCTAssertNil(model.records.first { $0.id == "broken" }?.review)
        XCTAssertEqual(try library.record("clip")?.review?.decision, .keep)
    }

    func testSameStatusProjectPublicationRefreshesReclassification() async throws {
        let (library, record) = try fixture()
        let model = ReviewModel(startup: false)
        model.overlayURL = library.root
        try await wait { model.overlayRecords.count == 1 }
        var candidate = Candidate(url: "https://example.com/clip", media: .video, beats: [])
        candidate.status = .checked
        candidate.recordId = record.id
        var project = FindProject(name: "test")
        project.candidates = [candidate]
        model.findEvent(.project(project))
        try await Task.sleep(for: .milliseconds(250))
        var updated = record
        updated.classification?.description = "reclassified, still checked"
        try library.save(updated)
        model.findEvent(.project(project))
        try await wait { model.overlayRecords.first?.classification?.description == "reclassified, still checked" }
        try await wait { model.catalogs[.overlay]?.records.first?.classification?.description == "reclassified, still checked" }
    }

    func testRemovedCandidatesInvalidateQueuedFoundRecordRead() async throws {
        let (library, record) = try fixture()
        let model = ReviewModel(startup: false)
        model.overlayURL = library.root
        try await wait { model.overlayRecords.count == 1 }
        var candidate = Candidate(url: "https://example.com/clip", media: .video, beats: [])
        candidate.status = .checked
        candidate.recordId = record.id
        var project = FindProject(name: "test")
        project.candidates = [candidate]
        var updated = record
        updated.classification?.description = "obsolete candidate refresh"
        try library.save(updated)
        model.findEvent(.project(project))
        project.candidates = []
        model.findEvent(.project(project))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.overlayRecords.first?.classification?.description, "before")
    }

    func testOldFindCompletionCannotClearReplacementRun() async throws {
        let (library, _) = try fixture()
        let (replacement, _) = try fixture()
        let model = ReviewModel(startup: false)
        model.overlayURL = library.root
        try await wait { model.overlayRecords.count == 1 }
        let oldGate = FindCompletionGate(), newGate = FindCompletionGate()
        model.startFind("original hunt", projectId: "old") { _ in await oldGate.wait() }
        let originalTask = try XCTUnwrap(model.findTask)
        while !(await oldGate.isWaiting) { await Task.yield() }
        model.overlayURL = replacement.root
        model.startFind("replacement hunt", projectId: "new") { _ in await newGate.wait() }
        let replacementTask = try XCTUnwrap(model.findTask)
        while !(await newGate.isWaiting) { await Task.yield() }
        await oldGate.release()
        await originalTask.value
        XCTAssertEqual(model.findJob, "replacement hunt")
        XCTAssertEqual(model.findProjectId, "new")
        XCTAssertTrue(model.findRunning)
        await newGate.release()
        await replacementTask.value
        XCTAssertFalse(model.findRunning)
    }

    func testQueuedFoundRecordsCannotPublishAfterSwitchingLibraries() async throws {
        let (library, record) = try fixture()
        let model = ReviewModel(startup: false)
        model.overlayURL = library.root
        try await wait { model.overlayRecords.count == 1 }
        var candidate = Candidate(url: "https://example.com/clip", media: .video, beats: [])
        candidate.status = .checked
        candidate.recordId = record.id
        var project = FindProject(name: "test")
        project.candidates = [candidate]
        model.findEvent(.project(project))
        model.overlayURL = nil
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(model.overlayRecords.isEmpty)
    }
}

private actor FindCompletionGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { continuation != nil }
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
}
