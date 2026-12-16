import XCTest
import SwiftUI
import AppKit
@testable import FindGoodKit
@testable import FindGoodApp

/// The Music tab drawn offscreen with fixture tracks (MUSIC_LIBRARY.md section 4), and its empty states, written as
/// PNGs to `FINDGOOD_SNAPSHOT_DIR` for a look (skipped when it isn't set). Nothing is launched or clicked; the
/// libraries are temp folders.
@MainActor
final class MusicTabSnapshotTests: XCTestCase {
    private var root: URL!
    override func setUp() { root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-music-shots-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func folder() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["FINDGOOD_SNAPSHOT_DIR"], !path.isEmpty else {
            throw XCTSkip("Set FINDGOOD_SNAPSHOT_DIR to draw the snapshots.")
        }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func render<V: View>(_ view: V, size: NSSize, to url: URL) throws {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    /// The Search window on its Music tab.
    private func window(_ model: ReviewModel, _ goodJunk: GoodJunkModel) -> some View {
        SearchWindow()
            .environmentObject(model)
            .environmentObject(model.search)
            .environmentObject(model.music)
            .environmentObject(model.publicDomain)
            .environmentObject(goodJunk)
            .preferredColorScheme(.light)
            .tint(Palette.blue)
    }

    /// Five tracks as CutGood files them: heard, used in two videos, not heard, dropped in by hand, another maker.
    private func tracks() throws -> [ClipRecord] {
        func note(_ json: String) throws -> MusicNote { try MusicNote.decoder.decode(MusicNote.self, from: Data(json.utf8)) }
        func track(_ id: String, _ name: String, seconds: Double, made: String, note: MusicNote?) -> ClipRecord {
            let path = "Made/2026-10/\(name)"
            var record = ClipRecord(id: id, source: .init(root: root.path, relativePath: path, byteSize: 2_600_000,
                                                          modified: ISO8601DateFormatter().date(from: made) ?? Date()))
            record.library = .init(relativePath: path, copiedAt: Date())
            record.media = ClipRecord.Media(durationSeconds: seconds, width: 0, height: 0)
            record.media?.codec = "mp3"
            record.music = note?.music(read: nil) ?? ClipRecord.Music()
            record.usage = note?.usage
            return record
        }
        let curious = try note("""
            { "schema": "cutgood.music-note.v1", "provider": "lyria", "providerName": "Lyria 3.5", "model": "lyria-3.5",
              "made": "2026-10-31T09:12:00Z", "vibe": "light and curious, plucked, steady", "why": "The tour of the upper deck wants a wink, not a fanfare.",
              "prompt": "Light, curious pizzicato strings with a clarinet over a steady pulse, 92 BPM. No drums, no vocals.",
              "madeFor": { "videoId": "v1", "videoTitle": "Qantas A380 Farewell", "segmentId": "s2", "segmentTitle": "The upper deck", "fromSeconds": 0, "toSeconds": 29.2 },
              "measured": { "seconds": 81.5, "tempoBPM": 92.0, "beats": 120, "bars": 30 },
              "heard": { "description": "Plucked strings tiptoe over a steady pulse; a clarinet takes the tune at 0:40 and the strings answer it.",
                         "instruments": ["pizzicato strings", "clarinet", "soft bass"], "mood": ["playful", "curious"], "energy": "medium", "density": "sparse",
                         "hasDrums": false, "hasVocals": false, "changes": "Builds gently for the first 40 seconds; the clarinet enters at 0:40; strings alone from 1:10 to the end.",
                         "goodFor": ["walkthroughs", "light reveals", "tours"], "weakSpots": ["ends abruptly"], "model": "gemini-3.8-flash", "at": "2026-10-31T09:12:31.482Z" },
              "uses": [] }
            """)
        let warm = try note("""
            { "schema": "cutgood.music-note.v1", "provider": "lyria", "providerName": "Lyria 3.5",
              "made": "2026-10-29T15:40:00Z", "vibe": "warm and unhurried", "prompt": "Warm cello and felt piano, unhurried, 70 BPM.",
              "madeFor": { "videoId": "v7", "videoTitle": "Emirates First Class", "segmentId": "s1", "segmentTitle": "Boarding" },
              "measured": { "seconds": 64.0, "tempoBPM": 70.0 },
              "heard": { "description": "A warm cello line over felt piano chords, slow and settled, swelling once near the end.",
                         "instruments": ["cello", "felt piano"], "mood": ["warm", "calm", "tender"], "energy": "low", "density": "sparse",
                         "hasDrums": false, "hasVocals": false, "goodFor": ["arrivals", "endings"] },
              "uses": [ { "videoId": "v7", "videoTitle": "Emirates First Class", "segmentId": "s1", "segmentTitle": "Boarding", "at": "2026-10-30T10:00:00Z", "how": "sent" },
                        { "videoId": "v8", "videoTitle": "Singapore Suites Review", "segmentId": "s4", "segmentTitle": "The bed", "at": "2026-10-31T08:00:00Z", "how": "sent" } ] }
            """)
        let hushed = try note("""
            { "schema": "cutgood.music-note.v1", "provider": "lyria", "providerName": "Lyria 3.5",
              "made": "2026-10-30T11:05:00Z", "vibe": "hushed and sparse, a little sad", "prompt": "Hushed, sparse solo piano with long gaps, 60 BPM.",
              "madeFor": { "videoId": "v1", "videoTitle": "Qantas A380 Farewell", "segmentId": "s5", "segmentTitle": "The last landing" },
              "measured": { "seconds": 95.0, "tempoBPM": 60.0 }, "heard": null, "uses": [] }
            """)
        let bright = try note("""
            { "schema": "cutgood.music-note.v1", "provider": "elevenlabs", "providerName": "ElevenLabs",
              "made": "2026-10-27T18:20:00Z", "vibe": "bright, driving, modern", "prompt": "Bright modern pop instrumental with a driving beat, 118 BPM.",
              "madeFor": { "videoId": "v3", "videoTitle": "Scoot 787 Review", "segmentId": "s1", "segmentTitle": "Opening" },
              "measured": { "seconds": 30.0, "tempoBPM": 118.0 },
              "heard": { "description": "Bright synth stabs and a four-on-the-floor kick drive straight ahead; no surprises.",
                         "instruments": ["synth", "kick drum", "claps"], "mood": ["energetic", "upbeat"], "energy": "high", "density": "busy",
                         "hasDrums": true, "hasVocals": false, "goodFor": ["openings", "montages"] },
              "uses": [] }
            """)
        return [track("fg1-curious", "2026-10-31 light and curious, plucked, steady · Lyria 3.5 · 1a2b3c4d.mp3", seconds: 81.5, made: "2026-10-31T09:12:00Z", note: curious),
                track("fg1-warm", "2026-10-29 warm and unhurried · Lyria 3.5 · 5e6f7a8b.mp3", seconds: 64, made: "2026-10-29T15:40:00Z", note: warm),
                track("fg1-hushed", "2026-10-30 hushed and sparse, a little sad · Lyria 3.5 · 9c0d1e2f.mp3", seconds: 95, made: "2026-10-30T11:05:00Z", note: hushed),
                track("fg1-byhand", "rain on the window bed.mp3", seconds: 120, made: "2026-10-20T10:00:00Z", note: nil),
                track("fg1-bright", "2026-10-27 bright, driving, modern · ElevenLabs · 3a4b5c6d.mp3", seconds: 30, made: "2026-10-27T18:20:00Z", note: bright)]
    }

    func testMusicTabSnapshots() throws {
        let out = try folder()
        let model = ReviewModel(startup: false)
        let goodJunk = GoodJunkModel()
        model.search.scope = .music
        model.music.showFixture(try tracks(), library: Library(root: root.appendingPathComponent("Music")))
        // The first track playing, the used one chosen.
        model.music.player.current = "fg1-curious"
        model.music.selection = "fg1-warm"
        try render(window(model, goodJunk), size: NSSize(width: 1600, height: 900), to: out.appendingPathComponent("music-tab.png"))

        // A track nothing was heard in, chosen; a search narrowing to it.
        model.music.player.current = nil
        model.music.query = MusicQuery(text: "qantas", use: .unused)
        model.music.selection = "fg1-hushed"
        try render(window(model, goodJunk), size: NSSize(width: 1600, height: 900), to: out.appendingPathComponent("music-tab-unheard.png"))

        model.music.query = MusicQuery(text: "trumpet")
        try render(window(model, goodJunk), size: NSSize(width: 1300, height: 600), to: out.appendingPathComponent("music-nothing-matches.png"))
    }

    func testMusicEmptyStateSnapshots() throws {
        let out = try folder()
        let goodJunk = GoodJunkModel()

        // A Music library with nothing filed yet.
        let empty = ReviewModel(startup: false)
        empty.search.scope = .music
        empty.music.showFixture([], library: Library(root: root.appendingPathComponent("Music")))
        try render(window(empty, goodJunk), size: NSSize(width: 1300, height: 600), to: out.appendingPathComponent("music-empty-no-tracks.png"))

        // No Music library: beside the Overlay library, it can be made.
        let none = ReviewModel(startup: false)
        none.search.scope = .music
        let overlay = root.appendingPathComponent("Overlay")
        try Library(root: overlay).label(.overlay)
        none.music.locate(overlay: overlay, broll: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertNil(none.music.library)
        try render(window(none, goodJunk), size: NSSize(width: 1300, height: 600), to: out.appendingPathComponent("music-empty-no-library.png"))
    }

    /// Gather's header lists the Music library beside the other two; at the window's narrowest it still fits.
    func testGatherListsTheMusicLibrary() throws {
        let out = try folder()
        let broll = Library(root: root.appendingPathComponent("Simon's B-roll")), overlay = Library(root: root.appendingPathComponent("Overlay SSD"))
        try broll.label(.broll, name: "Simon's B-roll")
        try overlay.label(.overlay, name: "Overlay SSD")
        let music = Library(root: root.appendingPathComponent("Music"))
        try FileManager.default.createDirectory(at: music.workspace, withIntermediateDirectories: true)
        try Data(#"{"schema": "findgood.library.v1", "kind": "music", "name": "Music"}"#.utf8).write(to: music.infoURL)

        let model = ReviewModel(startup: false)
        model.libraryURL = broll.root
        model.overlayURL = overlay.root
        // Found on its own, beside the Overlay library.
        let deadline = Date().addingTimeInterval(5)
        while model.music.library?.root.path != music.root.path || model.music.tracks == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(model.music.library?.root.path, music.root.path)
        XCTAssertEqual(model.music.info?.kind, .music)
        let gather = GatherWindow()
            .environmentObject(model)
            .environmentObject(model.review)
            .environmentObject(model.music)
            .environmentObject(GoodJunkModel())
            .preferredColorScheme(.light)
        try render(gather, size: NSSize(width: 1200, height: 720), to: out.appendingPathComponent("gather-header-1200.png"))
        try render(gather, size: NSSize(width: 1560, height: 720), to: out.appendingPathComponent("gather-header-1560.png"))
        model.libraryURL = nil
        model.overlayURL = nil
    }
}
