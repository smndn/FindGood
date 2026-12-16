import XCTest
@testable import CutGoodCore

/// CutGood works a segment's overlay out the same way Good Junk does: `fixture` is a copy of Good Junk's
/// docs/contracts/fixtures/overlay-progress.v1.json, which its own tests read (tests/overlay.test.ts). Keep the two the same.
final class OverlayProgressTests: XCTestCase {
    func testTheQueueLinesSayWhereEachSegmentIs() {
        var counts = GJOverlayCounts(); counts.footage = 86; counts.found = 86; counts.needs_hunting = 3
        func line(_ state: String, _ position: Int? = nil) -> String {
            GJOverlaySegment(segment_id: "s", title: "S", counts: counts, work: GJOverlayWork(state: state, position: position)).queueLine()
        }
        XCTAssertEqual(line("queued", 1), "Next")
        XCTAssertEqual(line("queued", 3), "Waiting · 3rd in line")
        XCTAssertEqual(line("queued", 12), "Waiting · 12th in line")
        XCTAssertEqual(line("queued", 22), "Waiting · 22nd in line")
        XCTAssertEqual(line("done"), "Done · 86 of 86")
        XCTAssertEqual(line("paused"), "Paused from CutGood")
        XCTAssertEqual(line("not_started"), "Not started")
        XCTAssertEqual(line("needs_hunting"), "3 beats not sent yet")
    }

    func testNewerAnswersReadWithMissingFields() throws {
        let json = #"{"segment_id":"s","title":"T","counts":{"found":3,"something_new":9},"work":{"state":"queued","position":2,"new":true}}"#
        let segment = try JSONDecoder().decode(GJOverlaySegment.self, from: Data(json.utf8))
        XCTAssertEqual(segment.counts.found, 3)
        XCTAssertEqual(segment.counts.footage, 0)
        XCTAssertEqual(segment.queueLine(), "Waiting · 2nd in line")
    }

    static let fixture = #"""
{
  "about": "goodjunk.overlay.v1: one segment worked out by Good Junk (src/overlay.ts segmentProgress) and by CutGood (CutGoodCore OverlayProgress). Both test suites read this; keep the copies the same.",
  "now": "2026-10-06T12:00:00.000Z",
  "paused": false,
  "sheet": [
    { "id": "B001", "line": 1, "words": "Scoot began in 2012.", "see": "Scoot 787 taxiing, yellow tail", "want": "video" },
    { "id": "B002", "line": 2, "words": "It flew to Sydney first.", "see": "Scoot 787 landing in Sydney", "want": "video" },
    { "id": "B003", "line": 3, "words": "Then Gold Coast.", "see": "Scoot 787 at Gold Coast airport", "want": "video" },
    { "id": "B004", "line": 4, "words": "Fares were low.", "see": "Scoot fare advert 2012", "want": "still" },
    { "id": "B005", "line": 5, "words": "Crews wore yellow.", "see": "Scoot cabin crew uniform launch", "want": "video" },
    { "id": "B006", "line": 6, "words": "The seats were tight.", "see": "Scoot economy cabin interior", "want": "video" },
    { "id": "B007", "line": 7, "words": "Changi was home.", "see": "Changi Terminal 2 exterior", "want": "still" },
    { "id": "B008", "line": 8, "words": "Tigerair joined later.", "see": "Tigerair A320 and Scoot 787 side by side", "want": "video" },
    { "id": "B009", "line": 9, "words": "The network grew.", "see": "Route map from Singapore", "want": "map" },
    { "id": "B010", "line": 10, "words": "Costs per seat fell.", "see": "Cost per seat chart", "want": "graphic" },
    { "id": "B011", "line": 11, "words": "How a low cost airline works.", "see": "Diagram of the low cost model", "want": "animation" },
    { "id": "B012", "line": 12, "words": "I flew it myself.", "see": "Presenter on camera", "want": "video", "skip": true },
    { "id": "B013", "line": 13, "words": "Then came the 787-9.", "see": "Scoot 787-9 delivery", "want": "video" },
    { "id": "B014", "line": 14, "words": "And it kept going.", "see": "Scoot fleet line up", "want": "either" }
  ],
  "marks": {
    "B001": { "chosen": true, "reviewed": true },
    "B009": { "made": "made" },
    "B010": { "made": "failed" },
    "B013": { "withdrawn": true }
  },
  "hunts": [
    {
      "id": "h1", "status": "done", "stage": "done", "error": null, "created_at": "2026-10-06T09:00:00.000Z", "updated_at": "2026-10-06T10:00:00.000Z",
      "lease_until": null, "worker_name": "Simon's Mac Studio",
      "beats": [
        { "id": "B001", "line": 1, "words": "Scoot began in 2012.", "see": "Scoot 787 taxiing, yellow tail", "want": "video" },
        { "id": "B002", "line": 2, "words": "It flew to Sydney first.", "see": "Scoot 787 landing in Sydney", "want": "video" },
        { "id": "B003", "line": 3, "words": "Then Gold Coast.", "see": "Scoot 787 at Gold Coast airport", "want": "video" },
        { "id": "B004", "line": 4, "words": "Fares were low.", "see": "Scoot fare advert 2012", "want": "still" },
        { "id": "B005", "line": 5, "words": "Crews wore yellow.", "see": "Scoot cabin crew uniform launch", "want": "video" },
        { "id": "B008", "line": 8, "words": "Tigerair joined later.", "see": "Tigerair A320 at Changi", "want": "video" },
        { "id": "B013", "line": 13, "words": "Then came the 787-9.", "see": "Scoot 787-9 delivery", "want": "video" }
      ]
    },
    {
      "id": "h2", "status": "cancelled", "stage": null, "error": "paused", "created_at": "2026-10-06T10:30:00.000Z", "updated_at": "2026-10-06T10:31:00.000Z",
      "lease_until": null, "worker_name": null,
      "beats": [ { "id": "B014", "line": 14, "words": "And it kept going.", "see": "Scoot fleet line up", "want": "either" } ]
    },
    {
      "id": "h3", "status": "running", "stage": "hunting", "error": null, "created_at": "2026-10-06T11:00:00.000Z", "updated_at": "2026-10-06T11:50:00.000Z",
      "lease_until": "2026-10-06T12:05:00.000Z", "worker_name": "Simon's Mac Studio", "beats_done": 3, "beats_total": 5,
      "beats": [ { "id": "B006", "line": 6, "words": "The seats were tight.", "see": "Scoot economy cabin interior", "want": "video" } ]
    },
    {
      "id": "h4", "status": "queued", "stage": null, "error": null, "created_at": "2026-10-06T11:30:00.000Z", "updated_at": "2026-10-06T11:30:00.000Z",
      "lease_until": null, "worker_name": null,
      "beats": [ { "id": "B007", "line": 7, "words": "Changi was home.", "see": "Changi Terminal 2 exterior", "want": "still" } ]
    }
  ],
  "results": [
    { "job_id": "h1", "beat_id": "B001", "clip_id": "c1", "fit": "exact", "tier": 1, "withdrawn": false },
    { "job_id": "h1", "beat_id": "B002", "clip_id": "c2", "fit": "exact", "tier": 1, "withdrawn": false },
    { "job_id": "h1", "beat_id": "B002", "clip_id": "c3", "fit": "close", "tier": 2, "withdrawn": false },
    { "job_id": "h1", "beat_id": "B003", "clip_id": "c4", "fit": "close", "tier": 1, "withdrawn": false },
    { "job_id": "h1", "beat_id": "B003", "clip_id": "c5", "fit": "loose", "tier": 1, "withdrawn": false },
    { "job_id": "h1", "beat_id": "B004", "clip_id": "c6", "fit": "exact", "tier": 3, "withdrawn": false },
    { "job_id": "h1", "beat_id": "B008", "clip_id": "c7", "fit": "exact", "tier": 1, "withdrawn": false },
    { "job_id": "h1", "beat_id": "B013", "clip_id": "c8", "fit": "exact", "tier": 1, "withdrawn": true },
    { "job_id": "h1", "beat_id": "B099", "clip_id": "c9", "fit": "exact", "tier": 1, "withdrawn": false }
  ],
  "expected": {
    "states": {
      "B001": "chosen", "B002": "has_options", "B003": "has_options", "B004": "has_options", "B005": "short",
      "B006": "hunting", "B007": "queued", "B008": "needs_hunting", "B009": "made", "B010": "made_failed",
      "B011": "to_make", "B012": "skipped", "B013": "short", "B014": "needs_hunting"
    },
    "flags": { "B003": ["no_exact"], "B004": ["creator"], "B005": ["short"], "B010": ["made_failed"], "B013": ["short", "withdrawn"] },
    "options": { "B001": 1, "B002": 2, "B003": 2, "B004": 1, "B008": 0, "B013": 0 },
    "counts": {
      "beats": 14, "skipped": 1, "footage": 10, "made_beats": 3, "needing": 13,
      "needs_hunting": 2, "queued": 1, "hunting": 1, "has_options": 3, "short": 2, "chosen": 1,
      "made": 1, "made_failed": 1, "making": 0, "to_make": 1,
      "found": 4, "hunted": 5, "ready": 3, "reviewed": 1, "to_review": 5
    },
    "percent": { "hunted": 38, "ready": 23, "reviewed": 7 },
    "work": "hunting",
    "first_to_review": "B003"
  }
}
"""#
}
