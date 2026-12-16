import XCTest
@testable import CutGoodCore

/// Audit probe (2026-11-27, beta-audit-fable): three searches at once on an index whose ranking isn't built yet.
/// `FootageRankingCache.value()` gives the first caller the build and every later one the same `DispatchWorkItem` to
/// `wait()` on; libdispatch allows one wait per block ("A block object may not be waited for more than once"), so the
/// second waiter traps. Seen three times in xctest on 2026-11-27 (FootageRanking.swift:181, from QuickFind.found).
final class AuditFableRankingProbeTests: XCTestCase {
    func testSeveralSearchesOnAColdIndexAllComeBack() {
        let words = ["qantas", "airbus", "landing", "sunset", "cabin", "galley", "wing", "taxi", "gate", "runway", "singapore", "tokyo"]
        let clips = (0..<30_000).map { i -> LibraryClip in
            // (Plain words then a number: "qantas12" as one word never answered "qantas", so no search could find anything.)
            let title = (0..<8).map { words[(i * 7 + $0 * 13) % words.count] + " " + String(i % 97) }.joined(separator: " ")
            var clip = LibraryClip(id: "c\(i)", libraryName: "Fixtures", libraryKind: "broll", relativePath: "c\(i).mov",
                                   durationSeconds: 20, title: title, text: title, shots: [])
            clip.searchContent = .init(description: title, tags: title, spoken: title)
            return clip
        }
        let index = FootageSearch.Index(clips, aliases: [])
        // One worker, so the build is slow enough for the others to arrive while it runs.
        index.ranking.forcedWorkers = 1
        let done = DispatchGroup()
        let found = OSAllocatedUnfairLockBox()
        for n in 0..<4 {
            done.enter()
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(n * 20)) {
                let hits = FootageSearch.ranked(.init(query: "qantas", partial: true), in: [index], limit: 20)
                found.add(hits.count)
                done.leave()
            }
        }
        XCTAssertEqual(done.wait(timeout: .now() + 120), .success)
        XCTAssertEqual(found.values.count, 4)
        // Each search found what one on the built index finds.
        let warm = FootageSearch.ranked(.init(query: "qantas", partial: true), in: [index], limit: 20).count
        XCTAssertGreaterThan(warm, 0)
        XCTAssertEqual(found.values, Array(repeating: warm, count: 4))
        XCTAssertTrue(found.values.allSatisfy { $0 > 0 })
    }
}

private final class OSAllocatedUnfairLockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [Int] = []
    func add(_ value: Int) { lock.lock(); kept.append(value); lock.unlock() }
    var values: [Int] { lock.lock(); defer { lock.unlock() }; return kept }
}
