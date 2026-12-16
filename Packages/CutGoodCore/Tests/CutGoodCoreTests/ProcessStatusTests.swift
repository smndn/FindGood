import XCTest
@testable import CutGoodCore

final class ProcessStatusTests: XCTestCase {
    func testFraction() {
        XCTAssertEqual(ProcessStatus.Amount.count(5, of: 20, "clip").fraction, 0.25)
        XCTAssertNil(ProcessStatus.Amount.count(5, of: nil, "clip").fraction)
        XCTAssertNil(ProcessStatus.Amount.count(0, of: 0, "clip").fraction)
        XCTAssertEqual(ProcessStatus.Amount.count(30, of: 20, "clip").fraction, 1)
    }

    func testClockAndLeft() {
        XCTAssertEqual(ProcessStatus.clock(7.9), "0:07")
        XCTAssertEqual(ProcessStatus.clock(245), "4:05")
        XCTAssertEqual(ProcessStatus.clock(3729), "1:02:09")
        XCTAssertEqual(ProcessStatus.left(20), "less than a minute left")
        XCTAssertEqual(ProcessStatus.left(185), "about 3 min left")
        XCTAssertEqual(ProcessStatus.left(4800), "about 1 h 20 min left")
        XCTAssertEqual(ProcessStatus.left(7200), "about 2 h left")
    }

    func testElapsedAndEstimate() {
        let start = Date(timeIntervalSince1970: 1_000)
        var status = ProcessStatus(title: "Transcribing the footage", progress: .count(5, of: 20, "clip"), startedAt: start)
        let now = start.addingTimeInterval(60)
        XCTAssertEqual(status.elapsed(now: now), 60)
        // A quarter done in a minute: three minutes left.
        XCTAssertEqual(status.remaining(now: now)!, 180, accuracy: 0.001)
        XCTAssertEqual(status.timeWords(now: now), "1:00 · about 3 min left")
        // Too early to guess.
        XCTAssertNil(status.remaining(now: start.addingTimeInterval(5)))
        XCTAssertEqual(status.timeWords(now: start.addingTimeInterval(5)), "0:05")
        // No whole, no guess; not running, no time at all.
        status.progress = .count(5, of: nil, "clip")
        XCTAssertNil(status.remaining(now: now))
        status.state = .failed
        XCTAssertNil(status.timeWords(now: now))
        // Waiting still counts its time, but makes no guess.
        status.state = .waiting
        status.progress = .count(5, of: 20, "clip")
        XCTAssertEqual(status.timeWords(now: now), "1:00")
    }
}
