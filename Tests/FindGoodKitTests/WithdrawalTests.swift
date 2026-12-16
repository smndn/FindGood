import XCTest
@testable import FindGoodKit
import CutGoodCore

/// Options sent to CutGood and thrown out since are withdrawn from the hunts they were sent for, once,
/// and noted on the clip's sidecar so a relaunch neither loses nor repeats them. Clips sent before
/// today's found check are checked again, a few per sweep. Nothing here reaches Good Junk or an AI.
final class WithdrawalTests: XCTestCase {
    let production = "prod_w4qyhb3ae16pk80zd7zn"
    let segment = "seg_8dff6gg4gvrt25nww6ej"

    func scratch(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-\(name)-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func record(_ id: String, url: String = "https://www.youtube.com/watch?v=Er8dOor4wCM", issues: [String] = [], version: String? = FoundCheck.promptVersion,
                sentFor beats: [String] = ["B001"], at: Date = Date(timeIntervalSince1970: 1_790_000_000)) -> ClipRecord {
        var record = ClipRecord(id: id, source: .init(root: "/r", relativePath: "Found/p/\(id).mp4", byteSize: 1_000_000, modified: .distantPast))
        record.classification = .init(tier: .definitely, kind: .bRoll, confidence: 1, description: "Ryanair 737 landing", tags: [], facets: [:],
                                      quality: 4, issues: issues, shot: .init(type: "wide", motion: "static", creatorInFrame: false), reason: "",
                                      model: "m", effort: nil, briefId: "b", promptVersion: version, at: Date())
        record.library = .init(relativePath: "Found/p/\(id).mp4", copiedAt: Date())
        var origin = ClipRecord.Origin(url: url)
        origin.title = "Ryanair 737 landing"
        origin.channel = "Plane Spotter Clips"
        record.origin = origin
        for beat in beats { record.markFound(.init(productionId: production, segmentId: segment, beatId: beat, at: at)) }
        return record
    }

    /// An Overlay library on disk, and a worker on it with its id already kept (as after its first heartbeat).
    func worker(_ root: URL, sent: Box) async -> GoodJunkWorker {
        let state = root.appendingPathComponent("state/goodjunk-worker.json")
        try? FileManager.default.createDirectory(at: state.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(["workerId": "wkr_test"]).write(to: state)
        let worker = GoodJunkWorker(client: GoodJunkClient(token: { "" }), libraries: .init(overlay: Library(root: root.appendingPathComponent("overlay"))),
                                    stateURL: state)
        await worker.setSendWithdrawals { workerId, production, segment, list in try await sent.take(workerId, production, segment, list) }
        return worker
    }

    actor Box {
        var calls: [(worker: String, production: String, segment: String, withdrawals: [GJWithdrawal])] = []
        var failing = false
        var refusal: GoodJunkError?
        var rechecked: [(project: String, ids: [String])] = []
        func take(_ worker: String, _ production: String, _ segment: String, _ list: [GJWithdrawal]) throws {
            if failing { throw URLError(.notConnectedToInternet) }
            if let refusal { throw refusal }
            calls.append((worker, production, segment, list))
        }
        func setFailing(_ value: Bool) { failing = value }
        func refuse(_ error: GoodJunkError?) { refusal = error }
        func recheck(_ project: String, _ ids: [String]) { rechecked.append((project, ids)) }
    }

    // MARK: Why a clip is thrown out

    func testReasonsAClipIsWithdrawn() {
        let sources = SourceList.builtIn
        XCTAssertNil(Withdrawals.reason(record("ok"), sources: sources))
        XCTAssertEqual(Withdrawals.reason(record("w", issues: ["obstructed", FoundCheck.stockWatermark]), sources: sources),
                       "Thrown out: a stock library's watermark is in the picture")
        // From a stock library's own site.
        XCTAssertEqual(Withdrawals.reason(record("g", url: "https://www.gettyimages.com/detail/video/ryanair/180580595"), sources: sources),
                       "Stock library preview: Getty Images")
        // Its uploader blocked since (another of their clips had a watermark).
        var blocked = sources
        XCTAssertTrue(blocked.block(.init(url: "https://www.youtube.com/watch?v=Er8dOor4wCM", channel: "Plane Spotter Clips")))
        XCTAssertEqual(Withdrawals.reason(record("u"), sources: blocked), "Blocked: Plane Spotter Clips posted footage with a stock library's watermark")
        // Turned down in FindGood: in Review, or in the project.
        var rejected = record("r")
        rejected.review = .init(decision: .reject)
        XCTAssertEqual(Withdrawals.reason(rejected, sources: sources), "Turned down in FindGood")
        var candidate = Candidate(url: "https://www.youtube.com/watch?v=Er8dOor4wCM", media: .video, beats: ["B001"])
        candidate.decision = .reject
        XCTAssertEqual(Withdrawals.reason(record("c"), sources: sources, candidate: candidate), "Turned down in FindGood")
        candidate.decision = nil
        candidate.blocked = "Stock library preview: Pond5"
        XCTAssertEqual(Withdrawals.reason(record("b"), sources: sources, candidate: candidate), "Stock library preview: Pond5")
    }

    func testPendingIsEveryBeatItWasSentForAndNotWithdrawnYet() {
        var getty = record("getty", issues: [FoundCheck.stockWatermark], sentFor: ["B001", "B004"])
        getty.markFound(.init(productionId: "prod_other", segmentId: "seg_other", beatId: "B002"))
        getty.foundFor![1].withdrawn = Date()
        let pending = Withdrawals.pending([getty, record("fine")], sources: .builtIn) { _, _, _ in nil }
        XCTAssertEqual(pending.map { "\($0.productionId)/\($0.segmentId)/\($0.beatId)/\($0.clipId)" },
                       ["\(production)/\(segment)/B001/getty", "prod_other/seg_other/B002/getty"])
        XCTAssertEqual(Set(pending.map(\.reason)), [FoundCheck.stockReason])
        // Noted as withdrawn, and kept that way when read again.
        let marked = Withdrawals.marked(getty, pending, at: Date(timeIntervalSince1970: 5))
        XCTAssertEqual(marked.foundFor?.map { $0.withdrawn != nil }, [true, true, true])
        XCTAssertEqual(marked.foundFor?.first?.withdrawnReason, FoundCheck.stockReason)
        XCTAssertTrue(marked.isWithdrawn(productionId: production, segmentId: segment, beatId: "B001"))
        XCTAssertTrue(Withdrawals.pending([marked], sources: .builtIn) { _, _, _ in nil }.isEmpty)
    }

    // MARK: The sweep

    func testTheSweepWithdrawsFromTheHuntsItWasSentForOnceAndAfterARelaunch() async throws {
        let root = scratch("withdraw")
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        try overlay.prepare()
        try overlay.save(record("getty", issues: [FoundCheck.stockWatermark], sentFor: ["B001", "B003"]))
        try overlay.save(record("fine", sentFor: ["B002"]))
        let sent = Box()
        // Offline the first time: nothing is noted, so it goes the next time, even after a relaunch.
        await sent.setFailing(true)
        var first: GoodJunkWorker? = await worker(root, sent: sent)
        let offline = try await first!.sweepSent(recheck: 0)
        XCTAssertEqual(offline.withdrawn, 0)
        XCTAssertEqual(try overlay.record("getty")?.foundFor?.compactMap(\.withdrawn), [])
        first = nil

        await sent.setFailing(false)
        let relaunched = await worker(root, sent: sent)
        let swept = try await relaunched.sweepSent(recheck: 0)
        XCTAssertEqual(swept.withdrawn, 2)
        let calls = await sent.calls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.worker, "wkr_test")
        XCTAssertEqual(calls.first?.production, production)
        XCTAssertEqual(calls.first?.segment, segment)
        XCTAssertEqual(calls.first?.withdrawals, [GJWithdrawal(beat_id: "B001", clip_id: "getty", reason: FoundCheck.stockReason),
                                                  GJWithdrawal(beat_id: "B003", clip_id: "getty", reason: FoundCheck.stockReason)])
        // On the sidecar, so it is sent once.
        let noted = try XCTUnwrap(try overlay.record("getty"))
        XCTAssertEqual(noted.foundFor?.map { $0.withdrawn != nil }, [true, true])
        XCTAssertNil(try overlay.record("fine")?.foundFor?.first?.withdrawn)
        let again = await worker(root, sent: sent)
        let twice = try await again.sweepSent(recheck: 0)
        XCTAssertEqual(twice.withdrawn, 0)
        let callsAfter = await sent.calls
        XCTAssertEqual(callsAfter.count, 1)
    }

    func testAGoodJunkWithoutTheCallIsTriedAgainButAGoneProductionIsNot() async throws {
        let root = scratch("refused")
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        try overlay.prepare()
        try overlay.save(record("getty", issues: [FoundCheck.stockWatermark]))
        let sent = Box()
        let worker = await worker(root, sent: sent)
        // Not deployed yet: a plain 404. Nothing is noted, so it goes once it is.
        await sent.refuse(GoodJunkError(status: 404, code: "not_found"))
        let early = try await worker.sweepSent(recheck: 0)
        XCTAssertEqual(early.withdrawn, 0)
        XCTAssertNil(try overlay.record("getty")?.foundFor?.first?.withdrawn)
        // The production is gone, or no longer his to edit: nothing to withdraw there, and not asked again.
        await sent.refuse(GoodJunkError(status: 404, code: "production_not_found", message: "No production of yours to withdraw from."))
        let gone = try await worker.sweepSent(recheck: 0)
        XCTAssertEqual(gone.withdrawn, 1)
        XCTAssertNotNil(try overlay.record("getty")?.foundFor?.first?.withdrawn)
    }

    func testTheRecheckIsBoundedAndWhatItThrowsOutIsWithdrawn() async throws {
        let root = scratch("recheck")
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        try overlay.prepare()
        // Ten clips sent with the v3 check, each a little later than the one before, and the project they're in.
        var project = FindProject(name: "Ryanair")
        project.id = GoodJunkWorker.projectId(productionId: production, segmentId: segment)
        for n in 0..<10 {
            let id = "clip\(n)"
            try overlay.save(record(id, url: "https://example.org/\(id)", version: "findgood.found.v3", at: Date(timeIntervalSince1970: 1_790_000_000 + Double(n) * 60)))
            var candidate = Candidate(url: "https://example.org/\(id)", media: .video, beats: ["B001"])
            candidate.recordId = id
            candidate.status = .checked
            candidate.matches = [.init(beat: "B001", fit: .exact)]
            project.candidates.append(candidate)
        }
        // One whose project doesn't have it checked can't be checked again, and doesn't take a turn.
        try overlay.save(record("orphan", url: "https://example.org/orphan", version: "findgood.found.v3", at: Date(timeIntervalSince1970: 1_800_000_000)))
        try FindProjects(library: overlay).save(project)

        let sent = Box()
        let worker = await worker(root, sent: sent)
        // The check sees a Getty watermark on the newest one.
        await worker.setRecheck { projectId, ids in
            await sent.recheck(projectId, ids)
            for id in ids {
                let recordId = String(id.split(separator: "/").last!)
                guard var record = try overlay.record(recordId) else { continue }
                record.classification?.promptVersion = FoundCheck.promptVersion
                if recordId == "clip9" { record.classification?.issues = [FoundCheck.stockWatermark] }
                try overlay.save(record)
            }
        }
        let swept = try await worker.sweepSent(recheck: 4)
        XCTAssertEqual(swept.rechecked, 4)
        let rechecked = await sent.rechecked
        XCTAssertEqual(rechecked.map(\.project), [project.id])
        // The four sent most recently, not the orphan.
        XCTAssertEqual(Set(rechecked.flatMap(\.ids)), Set(["clip9", "clip8", "clip7", "clip6"].map { Candidate.key("https://example.org/\($0)") }))
        XCTAssertEqual(swept.withdrawn, 1)
        let calls = await sent.calls
        XCTAssertEqual(calls.first?.withdrawals, [GJWithdrawal(beat_id: "B001", clip_id: "clip9", reason: FoundCheck.stockReason)])
        // The next sweep takes the next four; checked ones aren't checked again.
        let next = try await worker.sweepSent(recheck: 4)
        XCTAssertEqual(next.rechecked, 4)
        let all = await sent.rechecked
        XCTAssertEqual(Set(all.flatMap(\.ids)).count, 8)
        let selection = Withdrawals.toRecheck(overlay.loadRecords(), sources: .builtIn, limit: 10) { _ in true }
        XCTAssertEqual(Set(selection.map(\.id)), ["clip0", "clip1", "orphan"])
    }
}
