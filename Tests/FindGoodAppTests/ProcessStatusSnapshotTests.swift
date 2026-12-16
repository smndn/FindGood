import XCTest
import SwiftUI
import AppKit
import CutGoodCore
@testable import FindGoodKit
@testable import FindGoodApp

/// The job bar and a hunt from CutGood drawn offscreen with made-up state, written as PNGs to
/// `FINDGOOD_SNAPSHOT_DIR` for a look (skipped when it isn't set). Nothing is launched or clicked.
@MainActor
final class ProcessStatusSnapshotTests: XCTestCase {
    private func folder() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["FINDGOOD_SNAPSHOT_DIR"], !path.isEmpty else {
            throw XCTSkip("Set FINDGOOD_SNAPSHOT_DIR to draw the snapshots.")
        }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func render<V: View>(_ view: V, width: CGFloat, to url: URL) throws {
        let host = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true)
            .background(Palette.paper).environment(\.colorScheme, .light))
        let size = NSSize(width: width, height: max(80, host.fittingSize.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testJobBarSnapshot() throws {
        let out = try folder()
        var job = ArchiveJob(kind: .classify, title: "Classifying 3 trips",
                             engine: "Claude Code Opus 5.5 · medium, then Codex GPT-6 Sol · medium at a usage limit · 6 clips at once",
                             startedAt: Date().addingTimeInterval(-14 * 60))
        job.apply(.scanned(files: 412, bytes: 1_310_000_000_000))
        for n in 1...57 {
            let path = "2026-04 Doha/GX01\(String(format: "%04d", n)).MP4"
            job.apply(.finished(ClipRecord(id: path, source: .init(root: "/RAID", relativePath: path, byteSize: 3_100_000_000, modified: Date())),
                                fresh: n % 4 != 0, index: n, of: 412))
        }
        for (n, step) in ["Asking Claude Code claude-opus-5-5", "Drawing the contact sheet", "Reading its sound and pictures"].enumerated() {
            let path = "2026-04 Doha/GX0100\(70 + n).MP4"
            job.apply(.step(SourceFile(url: URL(fileURLWithPath: "/RAID/" + path), source: .init(root: "/RAID", relativePath: path, byteSize: 1, modified: Date())), step))
        }
        job.apply(.failed(SourceFile(url: URL(fileURLWithPath: "/RAID/x.MP4"), source: .init(root: "/RAID", relativePath: "2026-04 Doha/GX010031.MP4", byteSize: 1, modified: Date())),
                          reason: "Could not be opened: The file is damaged.", index: 31, of: 412))
        job.spentClips = 41; job.spentTokens = 41 * 9_200; job.spentCost = 4.10
        let log = ProcessLog()
        log.add("Started classifying 3 trips from /Volumes/RAID, with Claude Code Opus 5.5 · medium · 6 clips at once.", at: job.startedAt)
        log.add("Found 412 clips, 1.31 TB.", at: job.startedAt.addingTimeInterval(4))
        log.add("Definitely: 2026-04 Doha/GX010069.MP4 · 9180 tokens")
        let bars = VStack(spacing: 12) {
            JobBarContent(job: job, log: log) {}
            JobBarContent(job: job, log: log, startsOpen: true) {}
        }
        try render(bars, width: 980, to: out.appendingPathComponent("findgood-job-bar.png"))
    }

    func testHuntSnapshot() throws {
        let out = try folder()
        let review = ReviewModel(startup: false)
        let goodJunk = GoodJunkModel()
        goodJunk.attach(review)
        goodJunk.showFixture(overview: GatherFixture.overview, hunt: GatherFixture.hunt, name: "Scoot - Super Budget · Segment 1", done: 64, total: 69,
                             started: Date().addingTimeInterval(-47 * 60),
                             notes: ["Took Scoot - Super Budget · Segment 1 from CutGood: 69 beats.", "47 beats have B-roll of your own.",
                                     "Checking 18 clips already in the Overlay library…", "Hunting for 22 beats…", "B083–B087: 9 proposed.",
                                     "Fetching Scoot 787 pushback at Changi…", "Searching for B088–B092…"],
                             searching: true, live: GatherFixture.live)
        let production = try XCTUnwrap(GatherFixture.overview.productions.first)
        let segment = try XCTUnwrap(production.segments.first { $0.segment_id == GatherFixture.hunt.segment_id })
        let page = VStack(spacing: 0) {
            GoodJunkStrip()
            Rule()
            CutGoodSegmentView(production: production, segment: segment).frame(height: 900)
        }
        .environmentObject(review)
        .environmentObject(goodJunk)
        try render(page, width: 1100, to: out.appendingPathComponent("findgood-hunt.png"))
    }
}
