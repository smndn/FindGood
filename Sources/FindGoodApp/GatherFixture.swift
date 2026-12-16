import Foundation
import AVFoundation
import CutGoodCore
import FindGoodKit

/// `--gather web --overlay <folder> --gather-fixture`: a made-up Scoot production for snapshots of Gather's
/// From the web page, without signing in. Segment 1 being searched, Segment 2 queued behind it (with the
/// stale lease that made it look hunted), others done, Qantas not started, and two projects of your own.
/// Writes its Find projects into the `--overlay` folder (a scratch library), never anywhere else.
enum GatherFixture {
    static var isOn: Bool { CommandLine.arguments.contains("--gather-fixture") }
    static let thisMac = "Simon’s Mac Studio"
    /// `--fixture-player <file.mp4>`: that clip in the player instead of the page, paused 3 s in.
    @MainActor static let playerDemo: AVPlayer? = {
        let arguments = CommandLine.arguments
        guard isOn, let at = arguments.firstIndex(of: "--fixture-player"), arguments.indices.contains(at + 1) else { return nil }
        let player = AVPlayer(url: URL(fileURLWithPath: arguments[at + 1]))
        player.isMuted = true
        player.seek(to: CMTime(seconds: 3, preferredTimescale: 600))
        return player
    }()

    @MainActor static func install(_ review: ReviewModel, _ goodJunk: GoodJunkModel) {
        guard let overlay = review.overlayLibrary else { return }
        try? FileManager.default.createDirectory(at: overlay.root, withIntermediateDirectories: true)
        _ = try? overlay.label(.overlay, name: "Overlay")
        let store = FindProjects(library: overlay)
        for project in store.all() { try? store.delete(project.id) }
        for project in projects() { try? store.save(project) }
        review.reloadOverlay()
        let arguments = CommandLine.arguments
        func argument(_ name: String) -> String? { arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil } }
        // `--fixture-off`: Take hunts from CutGood switched off, nothing being searched.
        let off = arguments.contains("--fixture-off")
        goodJunk.takeHunts = !off
        goodJunk.showFixture(overview: overview, hunt: hunt, name: "Scoot - Super Budget · Segment 1", done: 64, total: 69,
                             started: Date().addingTimeInterval(-47 * 60),
                             notes: ["Took Scoot - Super Budget · Segment 1 from CutGood: 69 beats.", "47 beats have B-roll of your own.",
                                     "Checking 18 clips already in the Overlay library…", "B083–B087: 9 proposed.", "Searching for B088–B092…"],
                             searching: !off, live: live)
        // `--fixture-segment scoot-2`: another segment shown; `--fixture-segment none` shows a project
        // (`--fixture-project <id>`, else your first).
        let chosen = argument("--fixture-segment") ?? "scoot-1"
        goodJunk.selectedSegment = chosen == "none" ? nil : chosen
        if let project = argument("--fixture-project") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { review.projectId = project; review.projectPage = .footage }
        }
    }

    /// The hunt's live board, made up: round 1, a batch being searched, two downloads (one with bytes
    /// so far, one tried again), one waiting, and checks running and queued.
    static var live: FindRun.Live {
        var live = FindRun.Live(rounds: 2, finder: "Codex GPT-6.1 Sol · medium", clipCheck: "Claude Code Sonnet 5.5 · medium",
                                checker: "Claude Code Opus 5.5 · medium", deadline: Date().addingTimeInterval(2 * 3600 + 13 * 60))
        live.round = 1
        live.searching = ["B088", "B089", "B090", "B091", "B092"]
        live.downloads = [
            .init(id: "a", title: "Scoot 787 pushback at Changi", site: "youtube.com", beats: ["B084"], stage: .downloading, route: "this Mac",
                  bytes: 35_800_000, expected: 82_000_000, since: Date().addingTimeInterval(-40)),
            .init(id: "b", title: "Scoot cabin crew safety demo", site: "youtube.com", beats: ["B085", "B086"], stage: .lookingUp, route: "Warehouse",
                  attempt: 2, since: Date().addingTimeInterval(-90), lastTry: "youtube.com via this Mac pushed back"),
            .init(id: "c", title: "Changi T1 departures board", site: "straitstimes.com", beats: ["B087"])
        ]
        live.checks = [.init(id: "d", title: "Scoot A321neo landing Perth", beats: ["B083"], running: true),
                       .init(id: "e", title: "Scoot check-in queue", beats: ["B084"]), .init(id: "f", title: "Budget airline economics", beats: ["B083"])]
        live.failures = ["Scoot 1st anniversary ad: Longer than the limit (48 min), so left on the web."]
        return live
    }

    static let hunt = GJHunt(id: "hunt-s1", production_id: "scoot", segment_id: "scoot-1", segment_version: 3, kind: "full", beat_count: 69,
                             status: "running", worker_name: thisMac, progress: nil, error: nil, created_at: "2026-10-06T08:10:00.000Z",
                             updated_at: "2026-10-06T08:57:00.000Z", finished_at: nil, results: 212)

    static let lines: [(String, String)] = [
        ("Scoot started in 2012 as Singapore Airlines’ answer to the budget boom.", "Scoot’s first Boeing 777-200 in yellow livery at Changi, 2012"),
        ("It took over old 777s from its parent and crammed in more seats.", "Cabin of a Scoot 777 with tightly packed economy rows"),
        ("Then came the Dreamliners, bought new from Boeing.", "Scoot Boeing 787-9 Dreamliner taking off"),
        ("Tickets started at prices that seemed impossible.", "Scoot fare advert on a bus stop in Singapore"),
        ("Everything else costs extra: bags, meals, even a seat with a view.", "Scoot check-in desk with baggage fee sign"),
        ("The idea came from Europe, where Ryanair had shown the way.", "Ryanair Boeing 737-800 at Dublin Airport"),
        ("Long-haul low-cost was supposed to be impossible.", "Norwegian 787 parked at Gatwick, 2018"),
        ("Scoot flew to Sydney, Gold Coast and Perth within a year.", "Scoot aircraft landing at Sydney Airport"),
        ("It merged with Tigerair in 2017, taking its A320s too.", "Tigerair Airbus A320 at Changi Terminal 2"),
        ("Singapore Airlines A380s still flew the routes that paid.", "Singapore Airlines Airbus A380 taking off from Changi"),
        ("The pandemic grounded almost all of it.", "Rows of parked aircraft at Alice Springs storage, 2020"),
        ("Scoot came back first, on routes the big airline left alone.", "Scoot Embraer E190-E2 on the apron at Changi"),
    ]

    static func beat(_ n: Int, state: String, options: Int? = nil, flags: [String]? = nil) -> GJOverlayBeat {
        let line = lines[(n - 1) % lines.count]
        return GJOverlayBeat(id: String(format: "B%03d", n), line: n, words: line.0, see: line.1, want: state == "skipped" ? "skip" : "video",
                             state: state, options: options, best_fit: options.map { _ in n % 5 == 0 ? "close" : "exact" }, flags: flags)
    }

    /// Segment 1: 104 beats, 8 skipped; of the 96 to find, 81 with options, 4 nothing, 5 being searched, 6 waiting.
    static var segment1Beats: [GJOverlayBeat] {
        (1...104).map { n in
            if n % 13 == 0 { return beat(n, state: "skipped") }
            if (88...92).contains(n) { return beat(n, state: "hunting") }
            if n > 92 { return beat(n, state: "hunting") }
            if [17, 41, 66, 80].contains(n) { return beat(n, state: "short", options: 0, flags: ["short"]) }
            return beat(n, state: "has_options", options: 2 + n % 3, flags: n % 5 == 0 ? ["no_exact"] : [])
        }
    }

    static func counts(found: Int, footage: Int, short: Int = 0, hunting: Int = 0, queued: Int = 0, skipped: Int = 0, review: Int = 0) -> GJOverlayCounts {
        var c = GJOverlayCounts()
        c.footage = footage; c.found = found; c.has_options = found; c.short = short; c.hunting = hunting; c.queued = queued
        c.skipped = skipped; c.beats = footage + skipped; c.needing = footage; c.hunted = found; c.to_review = review; c.ready = found - review
        c.flags = ["short": short, "no_exact": max(0, review - short)]
        return c
    }

    /// A segment's counts worked out from its beats, as Good Junk does.
    static func counts(_ beats: [GJOverlayBeat]) -> GJOverlayCounts {
        func n(_ state: String) -> Int { beats.filter { $0.state == state }.count }
        var c = counts(found: n("has_options"), footage: beats.count - n("skipped"), short: n("short"), hunting: n("hunting"), queued: n("queued"),
                       skipped: n("skipped"), review: beats.filter { !($0.flags ?? []).isEmpty }.count)
        c.flags = ["short": n("short"), "no_exact": beats.filter { ($0.flags ?? []).contains("no_exact") }.count]
        return c
    }

    static func segment(_ id: String, _ title: String, state: String, position: Int? = nil, running: GJOverlayWork.Running? = nil,
                        counts: GJOverlayCounts, beats: [GJOverlayBeat]? = nil) -> GJOverlaySegment {
        let needing = max(1, counts.needing)
        return GJOverlaySegment(segment_id: id, title: title, sheet: GJOverlaySheetInfo(version: 2, beats: counts.beats), counts: counts,
                                percent: GJOverlayPercent(hunted: 100 * counts.hunted / needing, ready: 100 * counts.ready / needing),
                                work: GJOverlayWork(state: state, position: position, running: running), beats: beats)
    }

    static func doneBeats(_ total: Int, found: Int) -> [GJOverlayBeat] {
        (1...total).map { n in n <= found ? beat(n, state: "has_options", options: 3) : beat(n, state: "short", options: 0, flags: ["short"]) }
    }

    static var overview: GJHuntsOverview {
        let s1 = segment1Beats
        let s2 = (1...83).map { beat($0, state: "hunting") }
        return GJHuntsOverview(productions: [
            .init(id: "scoot", title: "Scoot - Super Budget", segments: [
                segment("scoot-1", "Segment 1", state: "hunting", position: 0,
                        running: .init(hunt_id: "hunt-s1", worker_name: thisMac, stage: "hunting", beats_done: 64, beats_total: 69),
                        counts: counts(s1), beats: s1),
                // Taken by this Mac before a restart: Good Junk still holds its lease, nothing works on it.
                segment("scoot-2", "Segment 2", state: "hunting", position: 1,
                        running: .init(hunt_id: "hunt-s2", worker_name: thisMac, stage: "library", beats_done: 0, beats_total: 83),
                        counts: counts(s2), beats: s2),
                segment("scoot-3", "Segment 3", state: "done", counts: counts(found: 70, footage: 74, short: 4, review: 9), beats: doneBeats(74, found: 70)),
                segment("scoot-4", "Segment 4", state: "done", counts: counts(found: 88, footage: 96, short: 8, review: 14), beats: doneBeats(96, found: 88)),
                segment("scoot-5", "Segment 5", state: "queued", position: 2, counts: counts(found: 0, footage: 41, queued: 41),
                        beats: (1...41).map { beat($0, state: "queued") }),
            ]),
            .init(id: "test", title: "Test", segments: [
                segment("test-1", "Segment 1", state: "done", counts: counts(found: 6, footage: 6), beats: doneBeats(6, found: 6)),
            ]),
            .init(id: "qantas", title: "Qantas Economy Plus", segments: [
                segment("qantas-1", "Segment 1", state: "not_started", counts: counts(found: 0, footage: 0)),
                segment("qantas-2", "Segment 2", state: "not_started", counts: counts(found: 0, footage: 0)),
            ]),
        ])
    }

    /// The Find projects on the drive: Segment 1's and Segment 4's (holding every beat ever sent, so their
    /// numbers don't match), and two of your own.
    static func projects() -> [FindProject] {
        func sheet(_ count: Int, source: BeatSource?) -> BeatSheet {
            BeatSheet(beats: (1...count).map { n in
                let line = lines[(n - 1) % lines.count]
                return Beat(id: String(format: "B%03d", n), line: n, words: line.0, see: line.1)
            }, script: "", source: source)
        }
        func project(_ id: String, _ name: String, beats: Int, source: BeatSource?, found: ClosedRange<Int>, web: ClosedRange<Int>) -> FindProject {
            var p = FindProject(name: name)
            p.id = id
            p.script = (1...beats).map { lines[($0 - 1) % lines.count].0 }.joined(separator: "\n")
            p.sheet = sheet(beats, source: source)
            p.sheet?.script = BeatSheet.fingerprint(p.script)
            for (range, library) in [(found, true), (web, false)] {
                for n in range {
                    let id = String(format: "B%03d", n)
                    for copy in 0..<(source == nil ? 3 : 1) {
                        var c = Candidate(url: "https://example.com/\(p.id)/\(id)/\(library)/\(copy)", media: .video, beats: [id])
                        c.status = .checked
                        c.matches = [.init(beat: id, fit: .exact)]
                        c.fromLibrary = library ? true : nil
                        c.sourceKind = "news"
                        c.title = "\(lines[(n - 1) % lines.count].1) (\(copy + 1))"
                        p.candidates.append(c)
                    }
                }
            }
            return p
        }
        return [
            project(GoodJunkWorker.projectId(productionId: "scoot", segmentId: "scoot-1"), "Scoot - Super Budget · Segment 1", beats: 82,
                    source: BeatSource(productionId: "scoot", segmentId: "scoot-1", segmentVersion: 3), found: 48...62, web: 63...87),
            project(GoodJunkWorker.projectId(productionId: "scoot", segmentId: "scoot-4"), "Scoot - Super Budget · Segment 4", beats: 160,
                    source: BeatSource(productionId: "scoot", segmentId: "scoot-4", segmentVersion: 2), found: 1...40, web: 41...115),
            project("singapore-a380-farewell", "Singapore A380 farewell", beats: 24, source: nil, found: 1...6, web: 7...15),
            project("air-india-1932", "Air India 1932", beats: 12, source: nil, found: 1...2, web: 3...5),
        ]
    }
}
