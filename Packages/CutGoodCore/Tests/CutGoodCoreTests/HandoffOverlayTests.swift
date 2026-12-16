import XCTest
@testable import CutGoodCore

/// Overlay inside a voiceover's compound (VIDEO_PROJECT_PHASE3.md §5): the Cutting Room's sections
/// export, and the overlay's own send (`PlacementFCPXML`) with a voiceover of recordings and pieces.
final class HandoffOverlayTests: XCTestCase {
    static let root = URL(fileURLWithPath: "/Volumes/SHOOT-3/Shoot")

    /// Over voiceover 03 of `HandoffBuilderTests.voiceoverFixture` (four pieces, 11.7 s of cut): found
    /// footage and a still on lane 1, a made animation and a placeholder on lane 2.
    static func overlay() -> [HandoffOverlayItem] {
        let found = URL(fileURLWithPath: "/Volumes/Overlay SSD/Found/p/arch & sky.mp4")
        return [
            HandoffOverlayItem(id: "B001", kind: .footage, startUs: 500_000, endUs: 3_200_000, file: found,
                               media: .init(width: 1920, height: 1080, rate: RationalRate(num: 30_000, den: 1001), frames: 1834, audioChannels: 2, audioSampleRate: 48_000),
                               sourceStartUs: 11_500_000, label: "B001 · Arch closing", assetName: "Arch <closing>", foundClipId: "fg1-abc", beatId: "B001"),
            HandoffOverlayItem(id: "B002", kind: .still, startUs: 3_200_000, endUs: 5_600_000, file: URL(fileURLWithPath: "/Volumes/Overlay SSD/Found/p/photo.jpg"),
                               media: .still(width: 1600, height: 1200), label: "B002 · Photo", foundClipId: "fg1-photo", beatId: "B002"),
            HandoffOverlayItem(id: "B003", kind: .made, startUs: 6_000_000, endUs: 9_000_000,
                               file: root.appendingPathComponent("Shoot.cuttingroom/exports/Animations/Passengers v2.mov"),
                               media: .init(width: 1920, height: 1080, rate: RationalRate(num: 30, den: 1), frames: 75),
                               label: "B003 · Passengers by year", assetName: "Passengers v2", beatId: "B003"),
            HandoffOverlayItem(id: "B004", kind: .placeholder, startUs: 9_500_000, endUs: 11_700_000, label: "Map: Route", beatId: "B004"),
        ]
    }

    static func build(overlay: [HandoffOverlayItem] = overlay()) throws -> Handoff {
        var voiceover = HandoffBuilderTests.voiceoverFixture(root: root).voiceovers[0]
        voiceover.overlay = overlay
        return try HandoffBuilderTests.buildVoiceovers(root: root, voiceovers: [voiceover])
    }

    /// Stills take turns zooming (Simon, 10 October 2026): the first pushes in from 82% to 86%, the next pulls out,
    /// each its size keyframed, never a plain scale beside it; footage keeps its scale.
    func testStillsTakeTurnsPushingInAndPullingOut() throws {
        var items = Self.overlay()
        items[3] = HandoffOverlayItem(id: "B004", kind: .still, startUs: 9_500_000, endUs: 11_700_000,
                                      file: URL(fileURLWithPath: "/Volumes/Overlay SSD/Found/p/map.jpg"), media: .still(width: 1600, height: 1200),
                                      label: "B004 · Map", foundClipId: "fg1-map", beatId: "B004")
        let spine = try Self.build(overlay: items).takes[2].sequence.spine
        let stills = spine.flatMap { $0.connected ?? [] }.filter { $0.kind == .still }
        XCTAssertEqual(stills.map(\.zoom), [HandoffZoom(from: 0.82, to: 0.86), HandoffZoom(from: 0.86, to: 0.82)])
        XCTAssertTrue(stills.allSatisfy { $0.scale == nil && $0.pushIn == nil })
        XCTAssertEqual(spine[0].connected?[0].scale, "0.85", "footage keeps its size")
    }

    /// The made animation (B003, 75 frames at 30 fps) with sound effects: two that overlap and one
    /// after the animation's end.
    static func withSounds() -> [HandoffOverlayItem] {
        var items = overlay()
        let sounds = root.appendingPathComponent("Shoot.cuttingroom/exports/Animations")
        items[2].sounds = [
            .init(id: "pop-1990", file: sounds.appendingPathComponent("Passengers v2 pop pop-1990.wav"), offsetUs: 500_000, durationUs: 420_000,
                  sampleRate: 48_000, channels: 2, level: -18, name: "Pop · the 1990 bar lands"),
            .init(id: "whoosh", file: sounds.appendingPathComponent("Passengers v2 whoosh whoosh.wav"), offsetUs: 700_000, durationUs: 1_520_000,
                  sampleRate: 44_100, channels: 1, level: -12, name: "Whoosh · 58× sweeps in"),
            .init(id: "late", file: sounds.appendingPathComponent("late.wav"), offsetUs: 2_600_000, durationUs: 300_000,
                  sampleRate: 48_000, channels: 2, level: -18, name: "Pop · after the end"),
        ]
        return items
    }

    /// A made animation sped up to fill its clip (`HandoffOverlayItem.speed`): the whole file over the
    /// clip's frames, a linear `timeMap` before its size, no "trimmed" or "short" marker, and its sounds
    /// at their times at that speed.
    func testASpedUpAnimationIsRetimedToFillItsClip() throws {
        var items = Self.withSounds()
        items[2].media = .init(width: 1920, height: 1080, rate: RationalRate(num: 30, den: 1), frames: 135)
        items[2].speed = 1.5
        items[2].sounds.removeLast()  // past the voiceover piece the animation is connected to
        let handoff = try Self.build(overlay: items)
        XCTAssertNoThrow(try handoff.validate())
        let connected = handoff.takes[2].sequence.spine[1].connected!
        let animation = connected[0]
        XCTAssertEqual(animation.start, "0s")
        // B003 is 6.0–9.0 s on the cut, 92 frames where it is connected (as without a speed).
        XCTAssertEqual(animation.duration, "92/30s", "the clip's own length")
        XCTAssertEqual(animation.timeMap, [HandoffTimePoint(time: "0s", value: "0s"), HandoffTimePoint(time: "92/30s", value: "135/30s")], "all 135 frames")
        XCTAssertTrue(animation.markers.isEmpty, "nothing cut off, nothing short")
        // The pop at 0.5 s into the animation comes 1/3 s (10 frames) into the clip.
        XCTAssertEqual(connected.map(\.name), ["B003 · Passengers by year", "Pop · the 1990 bar lands", "Whoosh · 58× sweeps in"])
        let at = { (text: String) -> Double in
            let parts = text.dropLast().split(separator: "/").compactMap { Double($0) }
            return parts.count == 2 ? parts[0] / parts[1] : parts[0]
        }
        XCTAssertEqual(at(connected[1].offset) - at(animation.offset), 10.0 / 30, accuracy: 0.0001)
        let xml = FCPXMLWriter.render(handoff)
        let map = """
            <timeMap>
            <timept time="0s" value="0s" interp="linear"/>
            <timept time="92/30s" value="135/30s" interp="linear"/>
            </timeMap>
            """
        let lines = xml.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let first = try XCTUnwrap(lines.firstIndex(of: "<timeMap>"))
        XCTAssertEqual(lines[first..<(first + 4)].joined(separator: "\n"), map)
        XCTAssertTrue(lines[first - 1].hasPrefix("<asset-clip ref=") && lines[first - 1].contains("name=\"B003 · Passengers by year\""), "inside the animation's clip")
        XCTAssertTrue(lines[first + 4].hasPrefix("<adjust-transform"), "before its size, as the DTD orders it")
        XCTAssertNoThrow(try XMLDocument(xmlString: xml))
        XCTAssertEqual(try Handoff.decode(try handoff.encoded()), handoff, "survives the document's JSON")

        // Slowed down (75 frames over 92): the same, to the file's last frame.
        items = Self.overlay()
        items[2].speed = 75.0 / 92
        let slowed = try Self.build(overlay: items).takes[2].sequence.spine[1].connected![0]
        XCTAssertEqual(slowed.duration, "92/30s")
        XCTAssertEqual(slowed.timeMap?.last, HandoffTimePoint(time: "92/30s", value: "75/30s"))
        // At its own speed nothing changes.
        XCTAssertEqual(FCPXMLWriter.render(try Self.build()), Self.sectionsGolden)

        // A map past the file's end doesn't validate.
        var bad = try Self.build(overlay: items)
        bad.takes[2].sequence.spine[1].connected![0].timeMap = [HandoffTimePoint(time: "0s", value: "0s"), HandoffTimePoint(time: "92/30s", value: "200/30s")]
        XCTAssertThrowsError(try bad.validate())
    }

    func testNoOverlayWritesNoConnectedItemsOrEffects() throws {
        let plain = try HandoffBuilderTests.buildVoiceovers(root: Self.root)
        XCTAssertEqual(try Self.build(overlay: []), plain)
        XCTAssertNil(plain.effects)
        XCTAssertFalse(String(decoding: try plain.encoded(), as: UTF8.self).contains("connected"))
        XCTAssertFalse(String(decoding: try plain.encoded(), as: UTF8.self).contains("effects"))
    }

    func testUnusableOverlayIsRefusedAndBadConnectedItemsDoNotValidate() throws {
        var items = Self.overlay()
        items[0].media = nil
        XCTAssertThrowsError(try Self.build(overlay: items))
        items = Self.overlay()
        items[1].id = "B001"
        XCTAssertThrowsError(try Self.build(overlay: items), "ids are unique")

        let handoff = try Self.build()
        var outside = handoff
        outside.takes[2].sequence.spine[0].connected![0].offset = "0s"
        XCTAssertThrowsError(try outside.validate(), "an item begins inside its parent")
        var tooLong = handoff
        tooLong.takes[2].sequence.spine[0].connected![0].duration = "60000/30s"
        XCTAssertThrowsError(try tooLong.validate(), "a clip stays inside its media")
        var noEffect = handoff
        noEffect.effects = nil
        XCTAssertThrowsError(try noEffect.validate())
    }

    // MARK: The overlay's own send, with recordings and pieces

    /// Two recordings cut into five pieces at 30 fps, with found footage, a still, a made animation and
    /// a placeholder over them.
    static func standalone() -> PlacementFCPXML.Document {
        let folder = URL(fileURLWithPath: "/Users/me/Voiceover")
        let vo = PlacementFCPXML.Voiceover(name: "Why this route", recordings: [
            .init(id: "rec-1", url: folder.appendingPathComponent("Recording 1.wav"), durationUs: 9_577_583, sampleRate: 48_000, channels: 1),
            .init(id: "rec-2", url: folder.appendingPathComponent("Recording 2.wav"), name: "Pickup", durationUs: 6_795_812, sampleRate: 48_000, channels: 1),
        ], pieces: [
            .init(recordingId: "rec-1", startUs: 50_000, endUs: 2_000_000), .init(recordingId: "rec-1", startUs: 2_000_000, endUs: 5_123_400),
            .init(recordingId: "rec-1", startUs: 7_456_700, endUs: 9_500_000), .init(recordingId: "rec-2", startUs: 300_000, endUs: 2_011_100),
            .init(recordingId: "rec-2", startUs: 3_900_000, endUs: 6_795_812),
        ])
        let placed = PlacedClip(clipId: "c1", libraryName: "Overlay SSD", libraryKind: "overlay", relativePath: "Found/p/arch.mp4", title: "Arch",
                                isStill: false, sourceStart: 11.5, sourceDuration: 61.2, fit: "exact")
        let still = PlacedClip(clipId: "s1", libraryName: "Overlay SSD", libraryKind: "overlay", relativePath: "Found/p/photo.jpg", title: "Photo",
                               isStill: true, sourceStart: 0, sourceDuration: 0, fit: "close")
        let slots = [
            PlacementSlot(id: "B001", beatId: "B001", startUs: 500_000, endUs: 3_200_000, kind: .footage(placed), label: "Arch closing"),
            PlacementSlot(id: "B002", beatId: "B002", startUs: 3_200_000, endUs: 5_600_000, kind: .footage(still), label: "Photo"),
            PlacementSlot(id: "B003", beatId: "B003", startUs: 6_000_000, endUs: 9_000_000, kind: .made(.animation), label: "Passengers by year"),
            PlacementSlot(id: "B004", beatId: "B004", startUs: 9_500_000, endUs: 11_700_000, kind: .made(.map), label: "Route"),
        ]
        let animation = PlacementFCPXML.MadeMedia(url: URL(fileURLWithPath: "/Users/me/Animations/anim-1/v2/video.mov"), width: 1920, height: 1080,
                                                  rate: RationalRate(num: 30, den: 1), frames: 75, hasAlpha: true, format: "prores-4444", name: "Passengers v2")
        return PlacementFCPXML.render(projectName: "Why this route", eventName: "CutGood", voiceover: vo, slots: slots,
                                      resolve: { URL(fileURLWithPath: "/Volumes/Overlay SSD/\($0.relativePath!)") },
                                      probe: { url in url.pathExtension == "jpg"
                                          ? .init(width: 1600, height: 1200, rate: nil, durationSeconds: 0, hasAudio: false, isStill: true)
                                          : .init(width: 1920, height: 1080, rate: RationalRate(num: 30000, den: 1001), durationSeconds: 61.2, hasAudio: true, isStill: false) },
                                      made: { $0.id == "B003" ? animation : nil }, exists: { _ in true })
    }

    func testTheStandaloneSendCutsRecordingsIntoPiecesWithOverlayOnThem() throws {
        let doc = Self.standalone()
        XCTAssertEqual(doc.made.map(\.id), ["B003"])
        XCTAssertEqual(doc.placeholders.map(\.id), ["B004"])
        XCTAssertEqual(doc.xml, Self.standaloneGolden)
        XCTAssertNoThrow(try XMLDocument(xmlString: doc.xml))
    }

    /// B001 paced by the channel's shot length (`ShotPacing`): two shots from two parts of one clip.
    static func withShots() -> [HandoffOverlayItem] {
        var items = overlay()
        var second = items[0]
        items[0].endUs = 1_900_000
        second.id = "B001-shot2"; second.startUs = 1_900_000; second.sourceStartUs = 30_000_000; second.label = "B001 · Arch closing, shot 2"
        items.insert(second, at: 1)
        return items
    }

    func testAPacedBeatsShotsAreClipsOneAfterAnother() throws {
        let spine = try Self.build(overlay: Self.withShots()).takes[2].sequence.spine
        let connected = try XCTUnwrap(spine[0].connected)
        XCTAssertEqual(connected.map(\.name), ["B001 · Arch closing", "B001 · Arch closing, shot 2", "B002 · Photo"])
        XCTAssertEqual(connected[0].lane, connected[1].lane)
        XCTAssertNotEqual(connected[0].start, connected[1].start, "another part of the same clip")
    }

    /// Final Cut's DTD, where it is available (`CUTGOOD_FCPXML_DTD`).
    func testFinalCutDTDValidationOfOverlay() throws {
        guard let dtdPath = ProcessInfo.processInfo.environment["CUTGOOD_FCPXML_DTD"], !dtdPath.isEmpty else {
            throw XCTSkip("Set CUTGOOD_FCPXML_DTD to Final Cut's FCPXMLv1_11.dtd to validate against it.")
        }
        let xmllint = "/usr/bin/xmllint"
        guard FileManager.default.isExecutableFile(atPath: xmllint) else { throw XCTSkip("xmllint is not installed") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cg-overlay-dtd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // libxml2 cannot resolve a DTD path with spaces in it.
        let dtd = directory.appendingPathComponent("FCPXMLv1_11.dtd")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: dtdPath), to: dtd)
        var projectOnly = try Self.build()
        projectOnly.options.projectOnly = true
        var spedUp = Self.withSounds()
        spedUp[2].media = .init(width: 1920, height: 1080, rate: RationalRate(num: 30, den: 1), frames: 135)
        spedUp[2].speed = 1.5
        spedUp[2].sounds.removeLast()
        for (name, xml) in [("sections-overlay", FCPXMLWriter.render(try Self.build())), ("sections-overlay-project-only", FCPXMLWriter.render(projectOnly)),
                            ("sections-overlay-sped-up", FCPXMLWriter.render(try Self.build(overlay: spedUp))),
                            ("sections-overlay-sounds", FCPXMLWriter.render(try Self.build(overlay: Self.withSounds()))),
                            ("sections-overlay-shots", FCPXMLWriter.render(try Self.build(overlay: Self.withShots()))),
                            ("standalone-overlay", Self.standalone().xml)] {
            let file = directory.appendingPathComponent("\(name).fcpxml")
            try xml.write(to: file, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: xmllint)
            process.arguments = ["--noout", "--dtdvalid", dtd.path, file.path]
            let pipe = Pipe()
            process.standardOutput = pipe; process.standardError = pipe
            try process.run(); process.waitUntilExit()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTAssertEqual(process.terminationStatus, 0, "\(name) fails Final Cut's DTD: \(output)")
        }
    }

    /// Writes the export for trying overlay in Final Cut by hand: a voiceover of 50 one-word pieces from
    /// two `say` recordings, with overlay near its start and near its end, in `CUTGOOD_OVERLAY_FCP_DIR`.
    /// That folder must hold what `make-fcp-media.py` makes: `manifest.json` (each recording's words, to
    /// the sample), `Shoot/A-Cam/A001.mov` and `A002.mov`, the recordings in the shoot's
    /// `exports/Voiceover/`, `Passengers v2.mov` in its `exports/Animations/`, and
    /// `Overlay SSD/Found/found clip.mp4` and `photo.jpg`. Prints where each item landed.
    func testWriteTheFinalCutOverlayTrial() throws {
        guard let path = ProcessInfo.processInfo.environment["CUTGOOD_OVERLAY_FCP_DIR"], !path.isEmpty else {
            throw XCTSkip("Set CUTGOOD_OVERLAY_FCP_DIR to write the Final Cut overlay trial.")
        }
        struct Manifest: Decodable {
            struct Recording: Decodable { var id: String; var file: String; var samples: Int64; var words: [Word] }
            struct Word: Decodable { var text: String; var first: Int64; var end: Int64 }
            var recordings: [Recording]
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true), root = folder.appendingPathComponent("Shoot", isDirectory: true)
        let name = ProcessInfo.processInfo.environment["CUTGOOD_OVERLAY_FCP_NAME"] ?? "P3WP3 overlay"
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
        // Each word its own piece, 30 ms either side of it: 50 cuts.
        let pad: Int64 = 1_440
        var pieces: [HandoffVoiceover.Piece] = []
        for recording in manifest.recordings {
            for word in recording.words {
                pieces.append(.init(recordingId: recording.id, startUs: (word.first - pad) * 125 / 6, endUs: ((word.end + pad) * 125 + 5) / 6))
            }
        }
        var cutStarts: [Int64] = [0]
        for piece in pieces { cutStarts.append(cutStarts.last! + piece.endUs - piece.startUs) }
        func span(_ from: Int, _ to: Int) -> (Int64, Int64) { (cutStarts[from], cutStarts[to + 1]) }
        let found = folder.appendingPathComponent("Overlay SSD/Found/found clip.mp4"), photo = folder.appendingPathComponent("Overlay SSD/Found/photo.jpg")
        let footage = HandoffOverlayItem.Media(width: 1920, height: 1080, rate: RationalRate(num: 30_000, den: 1001), frames: 1798, audioChannels: 2, audioSampleRate: 48_000)
        func item(_ id: String, _ kind: HandoffOverlayItem.Kind, _ words: (Int, Int), file: URL? = nil, media: HandoffOverlayItem.Media? = nil,
                  source: Int64 = 0) -> HandoffOverlayItem {
            let (start, end) = span(words.0, words.1)
            return HandoffOverlayItem(id: id, kind: kind, startUs: start, endUs: end, file: file, media: media, sourceStartUs: source,
                                      label: "\(id) · words \(words.0 + 1)–\(words.1 + 1)", foundClipId: file.map { _ in "fg-\(id)" }, beatId: id)
        }
        let overlay = [
            item("B01", .footage, (1, 3), file: found, media: footage, source: 10_000_000),
            item("B02", .still, (4, 5), file: photo, media: .still(width: 1600, height: 1200)),
            item("B03", .made, (43, 44), file: root.appendingPathComponent("Shoot.cuttingroom/exports/Animations/Passengers v2.mov"),
                 media: .init(width: 1920, height: 1080, rate: RationalRate(num: 30, den: 1), frames: 60)),
            item("B04", .footage, (45, 46), file: found, media: footage, source: 30_000_000),
            item("B05", .placeholder, (47, 48)),
            item("B06", .still, (49, 49), file: photo, media: .still(width: 1600, height: 1200)),
        ]
        let recordings = manifest.recordings.map {
            HandoffVoiceover.Recording(id: $0.id, file: URL(fileURLWithPath: $0.file), durationUs: $0.samples * 125 / 6, sampleRate: 48_000, channels: 1)
        }
        let voiceover = HandoffVoiceover(id: "vo-3", number: 3, title: "Counting", recordings: recordings, pieces: pieces, overlay: overlay)
        let fixture = HandoffBuilderTests.voiceoverFixture(root: root)
        let handoff = try Handoff.make(shoot: fixture.shoot, root: root, cut: fixture.cut, voiceovers: [voiceover],
                                       options: HandoffOptions(shootName: name, cutPresentation: .sections), words: { _ in nil },
                                       mediaStatus: { .available(root.appendingPathComponent($0.relativePath)) }, generator: "cutgood-mac/test", generatedAt: Date())
        let written = try HandoffExport.write(handoff: handoff, to: folder, baseName: name)
        // Where each item landed: its piece, the compound frame it starts on, and the piece's first frame.
        let spine = handoff.takes.first { $0.segmentId == "vo-3" }!.sequence.spine
        for (index, clip) in spine.enumerated() {
            for connected in clip.connected ?? [] {
                print("OVERLAY \(connected.name): on piece \(index + 1) of \(spine.count), piece at \(clip.offset) from \(clip.start), item offset \(connected.offset), duration \(connected.duration)")
            }
        }
        print("OVERLAY written: \(written.flat.path)")
    }

    static let sectionsGolden = #"""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE fcpxml>
        <fcpxml version="1.11">
          <resources>
            <format id="r1" name="FFVideoFormat1080p30" frameDuration="1/30s" width="1920" height="1080"/>
            <format id="r2" name="FFVideoFormat1080p30" frameDuration="1/30s" width="1920" height="1080" colorSpace="1-1-1 (Rec. 709)"/>
            <format id="r7" name="FFVideoFormat1080p2997" frameDuration="1001/30000s" width="1920" height="1080"/>
            <format id="r9" name="FFVideoFormatRateUndefined" width="1600" height="1200"/>
            <effect id="r12" name="Basic Title" uid=".../Titles.localized/Bumper:Opener.localized/Basic Title.localized/Basic Title.moti"/>
            <asset id="r3" name="A001.mov" start="0s" duration="600/30s" hasVideo="1" hasAudio="1" format="r1" audioSources="1" audioChannels="2" audioRate="48k">
              <media-rep kind="original-media" src="file:///Volumes/SHOOT-3/Shoot/A-Cam/A001.mov"/>
            </asset>
            <asset id="r4" name="A002.mov" start="0s" duration="450/30s" hasVideo="1" hasAudio="1" format="r1" audioSources="1" audioChannels="2" audioRate="48k">
              <media-rep kind="original-media" src="file:///Volumes/SHOOT-3/Shoot/A-Cam/A002.mov"/>
            </asset>
            <asset id="r5" name="Recording 1.wav" start="0s" duration="459724/48000s" hasVideo="0" hasAudio="1" audioSources="1" audioChannels="1" audioRate="48k">
              <media-rep kind="original-media" src="file:///Volumes/SHOOT-3/Shoot/Shoot.cuttingroom/exports/Voiceover/Recording%201.wav"/>
            </asset>
            <asset id="r6" name="Recording 2.wav" start="0s" duration="326199/48000s" hasVideo="0" hasAudio="1" audioSources="1" audioChannels="1" audioRate="48k">
              <media-rep kind="original-media" src="file:///Volumes/SHOOT-3/Shoot/Shoot.cuttingroom/exports/Voiceover/Recording%202.wav"/>
            </asset>
            <asset id="r8" name="Arch &lt;closing&gt;" start="0s" duration="1835834/30000s" hasVideo="1" hasAudio="1" format="r7" audioSources="1" audioChannels="2" audioRate="48k">
              <media-rep kind="original-media" src="file:///Volumes/Overlay%20SSD/Found/p/arch%20%26%20sky.mp4"/>
            </asset>
            <asset id="r10" name="photo.jpg" start="0s" duration="0s" hasVideo="1" hasAudio="0" format="r9">
              <media-rep kind="original-media" src="file:///Volumes/Overlay%20SSD/Found/p/photo.jpg"/>
            </asset>
            <asset id="r11" name="Passengers v2" start="0s" duration="75/30s" hasVideo="1" hasAudio="0" format="r1">
              <media-rep kind="original-media" src="file:///Volumes/SHOOT-3/Shoot/Shoot.cuttingroom/exports/Animations/Passengers%20v2.mov"/>
            </asset>
            <media id="r13" name="01 Intro">
              <sequence format="r2" tcStart="0s" tcFormat="NDF" audioLayout="stereo" audioRate="48k">
                <spine>
                  <asset-clip ref="r3" name="A001.mov" offset="0s" start="30/30s" duration="90/30s" format="r1" tcFormat="NDF" audioRole="dialogue.A-Cam">
                    <keyword start="30/30s" duration="90/30s" value="01 Intro"/>
                    <marker start="30/30s" duration="1/30s" value="Segment: 01 Intro"/>
                  </asset-clip>
                </spine>
              </sequence>
            </media>
            <media id="r14" name="02 Gate">
              <sequence format="r2" tcStart="0s" tcFormat="NDF" audioLayout="stereo" audioRate="48k">
                <spine>
                  <asset-clip ref="r4" name="A002.mov" offset="0s" start="60/30s" duration="90/30s" format="r1" tcFormat="NDF" audioRole="dialogue.A-Cam">
                    <keyword start="60/30s" duration="90/30s" value="02 Gate"/>
                    <marker start="60/30s" duration="1/30s" value="Segment: 02 Gate"/>
                  </asset-clip>
                </spine>
              </sequence>
            </media>
            <media id="r15" name="03 Why this route">
              <sequence format="r2" tcStart="0s" tcFormat="NDF" audioLayout="stereo" audioRate="48k">
                <spine>
                  <asset-clip ref="r5" name="Recording 1.wav" offset="0s" start="2400/48000s" duration="153/30s" tcFormat="NDF" audioRole="dialogue.Voiceover">
                    <adjust-volume>
                      <param name="amount">
                        <fadeOut duration="1/200s"/>
                      </param>
                    </adjust-volume>
                    <asset-clip ref="r8" lane="1" offset="26400/48000s" name="B001 · Arch closing" start="344344/30000s" duration="81/30s" format="r7" tcFormat="NDF" audioRole="effects">
                      <adjust-transform scale="0.85 0.85"/>
                    </asset-clip>
                    <video ref="r10" lane="1" offset="156000/48000s" name="B002 · Photo" start="0s" duration="72/30s">
                      <adjust-transform scale="0.82 0.82">
                        <param name="scale">
                          <keyframeAnimation>
                            <keyframe time="0s" value="0.82 0.82" curve="linear"/>
                            <keyframe time="72/30s" value="0.86 0.86" curve="linear"/>
                          </keyframeAnimation>
                        </param>
                      </adjust-transform>
                    </video>
                    <marker start="26400/48000s" duration="1/30s" value="B001" note="B001 · Arch closing"/>
                    <marker start="156000/48000s" duration="1/30s" value="B002" note="B002 · Photo"/>
                  </asset-clip>
                  <asset-clip ref="r5" name="Recording 1.wav" offset="153/30s" start="357921/48000s" duration="62/30s" tcFormat="NDF" audioRole="dialogue.Voiceover">
                    <adjust-volume>
                      <param name="amount">
                        <fadeIn duration="1/200s"/>
                        <fadeOut duration="1/200s"/>
                      </param>
                    </adjust-volume>
                    <asset-clip ref="r11" lane="2" offset="401121/48000s" name="B003 · Passengers by year" start="0s" duration="75/30s" format="r1" tcFormat="NDF">
                      <adjust-transform scale="0.85 0.85"/>
                      <marker start="74/30s" duration="1/30s" value="B003 · animation short" note="The animation is 17 frames shorter than the beat: it ends 17 frames early and nothing holds after it."/>
                    </asset-clip>
                    <marker start="401121/48000s" duration="1/30s" value="B003" note="B003 · Passengers by year"/>
                  </asset-clip>
                  <asset-clip ref="r6" name="Recording 2.wav" offset="215/30s" start="14400/48000s" duration="52/30s" tcFormat="NDF" audioRole="dialogue.Voiceover">
                    <adjust-volume>
                      <param name="amount">
                        <fadeIn duration="1/200s"/>
                        <fadeOut duration="1/200s"/>
                      </param>
                    </adjust-volume>
                  </asset-clip>
                  <asset-clip ref="r6" name="Recording 2.wav" offset="267/30s" start="186999/48000s" duration="87/30s" tcFormat="NDF" audioRole="dialogue.Voiceover">
                    <adjust-volume>
                      <param name="amount">
                        <fadeIn duration="1/200s"/>
                      </param>
                    </adjust-volume>
                    <title ref="r12" lane="2" offset="218999/48000s" name="Map: Route" start="0s" duration="66/30s">
                      <text><text-style ref="ts1">Map: Route</text-style></text>
                      <text-style-def id="ts1">
                        <text-style font="Helvetica Neue" fontSize="60" fontColor="1 1 1 1" alignment="center"/>
                      </text-style-def>
                      <adjust-transform scale="0.85 0.85"/>
                    </title>
                    <marker start="218999/48000s" duration="1/30s" value="B004" note="Map: Route"/>
                  </asset-clip>
                </spine>
              </sequence>
            </media>
            <media id="r16" name="04 Boarding">
              <sequence format="r2" tcStart="0s" tcFormat="NDF" audioLayout="stereo" audioRate="48k">
                <spine>
                  <asset-clip ref="r3" name="A001.mov" offset="0s" start="300/30s" duration="90/30s" format="r1" tcFormat="NDF" audioRole="dialogue.A-Cam">
                    <keyword start="300/30s" duration="90/30s" value="04 Boarding"/>
                    <marker start="300/30s" duration="1/30s" value="Segment: 04 Boarding"/>
                  </asset-clip>
                </spine>
              </sequence>
            </media>
          </resources>
          <library>
            <event name="Shoot (CutGood)">
              <asset-clip ref="r3" name="A001.mov" start="0s" duration="600/30s" format="r1" tcFormat="NDF" audioRole="dialogue.A-Cam">
                <keyword start="0s" duration="600/30s" value="Talking to camera"/>
                <keyword start="0s" duration="600/30s" value="A-Cam"/>
                <keyword start="30/30s" duration="90/30s" value="01 Intro"/>
                <keyword start="300/30s" duration="90/30s" value="04 Boarding"/>
              </asset-clip>
              <asset-clip ref="r4" name="A002.mov" start="0s" duration="450/30s" format="r1" tcFormat="NDF" audioRole="dialogue.A-Cam">
                <keyword start="0s" duration="450/30s" value="Talking to camera"/>
                <keyword start="0s" duration="450/30s" value="A-Cam"/>
                <keyword start="60/30s" duration="90/30s" value="02 Gate"/>
              </asset-clip>
              <asset-clip ref="r5" name="Recording 1.wav" start="0s" duration="459724/48000s" tcFormat="NDF" audioRole="dialogue.Voiceover">
                <keyword start="0s" duration="459724/48000s" value="03 Why this route"/>
              </asset-clip>
              <asset-clip ref="r6" name="Recording 2.wav" start="0s" duration="326199/48000s" tcFormat="NDF" audioRole="dialogue.Voiceover">
                <keyword start="0s" duration="326199/48000s" value="03 Why this route"/>
              </asset-clip>
              <asset-clip ref="r8" name="Arch &lt;closing&gt;" start="0s" duration="1835834/30000s" format="r7" tcFormat="NDF" audioRole="effects">
                <keyword start="0s" duration="1835834/30000s" value="03 Why this route"/>
              </asset-clip>
              <asset-clip ref="r11" name="Passengers v2" start="0s" duration="75/30s" format="r1" tcFormat="NDF">
                <keyword start="0s" duration="75/30s" value="03 Why this route"/>
              </asset-clip>
              <ref-clip ref="r13" name="01 Intro" start="0s" duration="3/1s"/>
              <ref-clip ref="r14" name="02 Gate" start="0s" duration="3/1s"/>
              <ref-clip ref="r15" name="03 Why this route" start="0s" duration="59/5s"/>
              <ref-clip ref="r16" name="04 Boarding" start="0s" duration="3/1s"/>
            </event>
          </library>
        </fcpxml>
        """# + "\n"
    static let standaloneGolden = #"""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE fcpxml>
        <fcpxml version="1.11">
          <resources>
            <format id="r1" name="FFVideoFormat1080p30" frameDuration="1/30s" width="1920" height="1080"/>
            <format id="r2" name="FFVideoFormat1080p2997" frameDuration="1001/30000s" width="1920" height="1080"/>
            <format id="r3" name="FFVideoFormatRateUndefined" width="1600" height="1200"/>
            <effect id="e1" name="Basic Title" uid=".../Titles.localized/Bumper:Opener.localized/Basic Title.localized/Basic Title.moti"/>
            <asset id="a1" name="Recording 1.wav" start="0s" duration="459724/48000s" hasVideo="0" hasAudio="1" audioSources="1" audioChannels="1" audioRate="48000">
              <media-rep kind="original-media" src="file:///Users/me/Voiceover/Recording%201.wav"/>
            </asset>
            <asset id="a2" name="Pickup" start="0s" duration="326199/48000s" hasVideo="0" hasAudio="1" audioSources="1" audioChannels="1" audioRate="48000">
              <media-rep kind="original-media" src="file:///Users/me/Voiceover/Recording%202.wav"/>
            </asset>
            <asset id="a3" name="Arch" start="0s" duration="1836/30s" hasVideo="1" hasAudio="1" format="r2" audioSources="1" audioChannels="2" audioRate="48000">
              <media-rep kind="original-media" src="file:///Volumes/Overlay%20SSD/Found/p/arch.mp4"/>
            </asset>
            <asset id="a4" name="Photo" start="0s" duration="0s" hasVideo="1" hasAudio="0" format="r3">
              <media-rep kind="original-media" src="file:///Volumes/Overlay%20SSD/Found/p/photo.jpg"/>
            </asset>
            <asset id="a5" name="Passengers v2" start="0s" duration="75/30s" hasVideo="1" format="r1" hasAudio="0" videoSources="1">
              <media-rep kind="original-media" src="file:///Users/me/Animations/anim-1/v2/video.mov"/>
            </asset>
          </resources>
          <library>
            <event name="CutGood">
              <project name="Why this route">
                <sequence format="r1" duration="354/30s" tcStart="0s" tcFormat="NDF" audioLayout="stereo" audioRate="48k">
                  <spine>
                    <asset-clip ref="a1" name="Recording 1.wav" offset="0s" start="2400/48000s" duration="59/30s" tcFormat="NDF" audioRole="dialogue">
                      <asset-clip ref="a3" lane="1" offset="26400/48000s" name="B001 · Arch" start="345/30s" duration="81/30s" format="r2" tcFormat="NDF" audioRole="effects"/>
                      <marker start="26400/48000s" duration="1/30s" value="B001 · exact option 1/1" note="Arch closing"/>
                    </asset-clip>
                    <asset-clip ref="a1" name="Recording 1.wav" offset="59/30s" start="96000/48000s" duration="94/30s" tcFormat="NDF" audioRole="dialogue">
                      <adjust-volume>
                        <param name="amount">
                          <fadeOut duration="1/200s"/>
                        </param>
                      </adjust-volume>
                      <video ref="a4" lane="1" offset="97/30s" name="B002 · Photo" start="0s" duration="72/30s">
                        <adjust-crop mode="pan">
                          <pan-rect left="0" top="0" right="0" bottom="0"/>
                          <pan-rect left="5.33" top="4.00" right="5.33" bottom="4.00"/>
                        </adjust-crop>
                      </video>
                      <marker start="97/30s" duration="1/30s" value="B002 · close option 1/1" note="Photo"/>
                    </asset-clip>
                    <asset-clip ref="a1" name="Recording 1.wav" offset="153/30s" start="357921/48000s" duration="62/30s" tcFormat="NDF" audioRole="dialogue">
                      <adjust-volume>
                        <param name="amount">
                          <fadeIn duration="1/200s"/>
                          <fadeOut duration="1/200s"/>
                        </param>
                      </adjust-volume>
                      <asset-clip ref="a5" lane="2" offset="401121/48000s" name="B003 · Passengers by year" start="0s" duration="75/30s" format="r1" tcFormat="NDF">
                        <marker start="74/30s" duration="1/30s" value="B003 · animation short" note="The animation is 17 frames shorter than the beat: it ends 17 frames early and nothing holds after it."/>
                      </asset-clip>
                      <marker start="401121/48000s" duration="1/30s" value="B003 · animation" note="Passengers by year"/>
                    </asset-clip>
                    <asset-clip ref="a2" name="Pickup" offset="215/30s" start="14400/48000s" duration="52/30s" tcFormat="NDF" audioRole="dialogue">
                      <adjust-volume>
                        <param name="amount">
                          <fadeIn duration="1/200s"/>
                          <fadeOut duration="1/200s"/>
                        </param>
                      </adjust-volume>
                    </asset-clip>
                    <asset-clip ref="a2" name="Pickup" offset="267/30s" start="186999/48000s" duration="87/30s" tcFormat="NDF" audioRole="dialogue">
                      <adjust-volume>
                        <param name="amount">
                          <fadeIn duration="1/200s"/>
                        </param>
                      </adjust-volume>
                      <title ref="e1" lane="2" offset="218999/48000s" name="Map: Route" start="0s" duration="66/30s">
                        <text><text-style ref="tsB004">MAP: Route</text-style></text>
                        <text-style-def id="tsB004">
                          <text-style font="Helvetica Neue" fontSize="60" fontColor="1 1 1 1" alignment="center"/>
                        </text-style-def>
                      </title>
                      <marker start="218999/48000s" duration="1/30s" value="B004 · map" note="Route"/>
                    </asset-clip>
                  </spine>
                </sequence>
              </project>
            </event>
          </library>
        </fcpxml>
        """# + "\n"
}

/// Holds in the voice to Final Cut (docs/OWN_MEDIA.md, "Holds"): a `<gap>` named "Hold" in the voice
/// at its place, whole frames long, the pieces either side fading into it; the overlay with its times
/// on the cut with the holds in, so an item in a hold is connected to its gap and those after it move
/// later by it. No holds: the document it always was.
final class HandoffHoldTests: XCTestCase {
    static let root = HandoffOverlayTests.root
    /// 2 s where the first piece ends (5.0734 s on the cut) and 1 s inside the second (at 6.0 s).
    static let holds = [HandoffVoiceover.Hold(atUs: 5_073_400, durationUs: 2_000_000), HandoffVoiceover.Hold(atUs: 6_000_000, durationUs: 1_000_000)]
    /// A meme filling the first hold from half a second in; the fixture's B004, 3 s later.
    static func overlay() -> [HandoffOverlayItem] {
        var b004 = HandoffOverlayTests.overlay()[3]
        b004.startUs += 3_000_000; b004.endUs += 3_000_000
        return [HandoffOverlayItem(id: "M001", kind: .placeholder, startUs: 5_573_400, endUs: 6_573_400, label: "Meme: Shrug"), b004]
    }
    static func voiceover(holds: [HandoffVoiceover.Hold] = holds, overlay: [HandoffOverlayItem] = overlay()) -> HandoffVoiceover {
        var voiceover = HandoffBuilderTests.voiceoverFixture(root: root).voiceovers[0]
        voiceover.holds = holds
        voiceover.overlay = overlay
        return voiceover
    }
    static func time(_ text: String?) -> RationalTime? { text.flatMap { RationalTime(fcpxml: $0) } }

    func testEachHoldIsAGapInTheVoiceAndTheOverlayMovesWithIt() throws {
        let handoff = try HandoffBuilderTests.buildVoiceovers(root: Self.root, voiceovers: [Self.voiceover()])
        let spine = handoff.takes[2].sequence.spine
        XCTAssertEqual(spine.map(\.isGap), [false, true, false, true, false, false, false], "the second piece split around its hold")
        XCTAssertEqual(spine.filter(\.isGap).map(\.gapName), ["Hold", "Hold"])
        XCTAssertEqual(spine.filter(\.isGap).map { Self.time($0.duration) }, [RationalTime(num: 2, den: 1), RationalTime(num: 1, den: 1)])
        // Back to back, the gaps' 90 frames added to the pieces'.
        var at = RationalTime.zero
        for clip in spine { XCTAssertEqual(Self.time(clip.offset), at); at = at.adding(Self.time(clip.duration)!)! }
        // The second piece goes on in its recording after its hold: the same samples, cut in two.
        let plain = try HandoffBuilderTests.buildVoiceovers(root: Self.root)
        let plainSpine = plain.takes[2].sequence.spine
        XCTAssertEqual(spine[2].start, plainSpine[1].start)
        XCTAssertEqual(spine[0].start, plainSpine[0].start); XCTAssertEqual(spine[5].start, plainSpine[2].start)
        XCTAssertEqual(spine[5].duration, plainSpine[2].duration)
        // The sound fades into and out of each hold.
        XCTAssertNotNil(spine[0].fadeOut); XCTAssertNotNil(spine[2].fadeIn); XCTAssertNotNil(spine[2].fadeOut); XCTAssertNotNil(spine[4].fadeIn)
        XCTAssertTrue(spine.filter(\.isGap).allSatisfy { $0.fadeIn == nil && $0.fadeOut == nil })

        // The meme hangs off the first hold's gap, half a second (15 frames) in, a second long.
        let meme = try XCTUnwrap(spine[1].connected?.first)
        XCTAssertEqual(meme.name, "Meme: Shrug")
        XCTAssertEqual(Self.time(meme.offset), RationalTime(num: 1, den: 2))
        XCTAssertEqual(Self.time(meme.duration), RationalTime(num: 1, den: 1))
        // B004, 3 s later on the cut with its holds, sits where it always did on the last piece.
        let route = try XCTUnwrap(spine[6].connected?.first)
        let plainRoute = try XCTUnwrap(try HandoffOverlayTests.build().takes[2].sequence.spine[3].connected?.first)
        XCTAssertEqual(route.offset, plainRoute.offset)
        XCTAssertEqual(route.duration, plainRoute.duration)
        XCTAssertTrue(FCPXMLWriter.render(handoff).contains("<gap name=\"Hold\" offset=\"153/30s\" start=\"0s\" duration=\"60/30s\">"))
    }

    func testNoHoldsIsTheDocumentItAlwaysWas() throws {
        var voiceover = HandoffBuilderTests.voiceoverFixture(root: Self.root).voiceovers[0]
        voiceover.overlay = HandoffOverlayTests.overlay()
        voiceover.holds = []
        let handoff = try HandoffBuilderTests.buildVoiceovers(root: Self.root, voiceovers: [voiceover])
        XCTAssertEqual(FCPXMLWriter.render(handoff), HandoffOverlayTests.sectionsGolden, "byte for byte")
        XCTAssertEqual(handoff, try HandoffOverlayTests.build())
    }

    func testAHoldAtTheStartAndTheEnd() throws {
        let voiceover = Self.voiceover(holds: [.init(atUs: 0, durationUs: 1_000_000), .init(atUs: 11_723_612, durationUs: 500_000)], overlay: [])
        let spine = try HandoffBuilderTests.buildVoiceovers(root: Self.root, voiceovers: [voiceover]).takes[2].sequence.spine
        XCTAssertEqual(spine.map(\.isGap), [true, false, false, false, false, true])
        XCTAssertNotNil(spine[1].fadeIn); XCTAssertNotNil(spine[4].fadeOut)
        XCTAssertEqual(Self.time(spine[5].duration), RationalTime(num: 15, den: 30))
    }

    /// The video's send: the gaps in the "Voice" storyline, the meme on the holder's frames in the hold.
    func testTheVideosSendHasTheHoldsInItsVoice() throws {
        var video = HandoffVideoTests.video()
        guard case .voiceover(var voiceover) = video.blocks[1] else { return XCTFail("the fixture's voiceover") }
        voiceover.holds = Self.holds
        voiceover.overlay = [Self.overlay()[0]]
        video.blocks[1] = .voiceover(voiceover)
        let handoff = try HandoffVideoTests.build(video)
        let holder = try XCTUnwrap(handoff.segmentProject("02 Why this route")?.sequence.spine.first)
        let voice = try XCTUnwrap(holder.storylines?.first)
        let length = voice.spine.reduce(RationalTime.zero) { $0.adding(Self.time($1.duration)!)! }
        XCTAssertEqual(Self.time(holder.duration), length, "the voice with its holds")
        XCTAssertGreaterThanOrEqual(length, RationalTime(num: 354 + 90, den: 30))
        XCTAssertEqual(voice.spine.filter(\.isGap).count, 2)
        let meme = try XCTUnwrap(holder.connected?.first)
        XCTAssertEqual(Self.time(meme.offset), RationalTime(num: 153 + 15, den: 30))
    }
}

/// Holds on an on-camera section (docs/OWN_MEDIA.md, "Holds"): kept on the cut's segment after a kept
/// range, the section's time map, and the send: black a `<gap>`, a freeze frame a still over its gap.
final class SectionHoldTests: XCTestCase {
    /// The video fixture with section 01 Intro (s1, one placement) cut in two ranges, 1–2 s and 3–4 s.
    static func video(holds: [VoiceoverHold], frames: [String: HandoffVideo.Section.FreezeFrame] = [:]) -> HandoffVideo {
        var video = HandoffVideoTests.video()
        var cut = video.footage!.cut!
        var edit = cut.segments[0].clips[0].edit
        edit.ranges = [edit.ranges[0], edit.ranges[0]]
        edit.ranges[0].endUs = 2_000_000
        edit.ranges[1].id = "s1-p-r1"; edit.ranges[1].startUs = 3_000_000
        cut.segments[0].clips[0].edit = edit
        cut.segments[0].holds = holds
        video.footage!.cut = cut
        guard case .section(var intro) = video.blocks[0] else { return video }
        intro.freezeFrames = frames
        video.blocks[0] = .section(intro)
        return video
    }
    static func hold(_ id: String, after range: String, _ us: Int64, _ picture: VoiceoverHold.Picture = .black) -> VoiceoverHold {
        VoiceoverHold(id: id, afterWordId: nil, durationUs: us, picture: picture, afterRangeId: "s1-p:\(range)")
    }
    static func time(_ text: String?) -> RationalTime? { text.flatMap { RationalTime(fcpxml: $0) } }

    func testASegmentWithNoHoldsIsTheFileItWas() throws {
        let segment = CutSegment(id: "s", title: "Intro", clips: [])
        let data = try ShootStore.encoder().encode(segment)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("holds"))
        XCTAssertEqual(try ShootStore.encoder().encode(try JSONDecoder().decode(CutSegment.self, from: data)), data)
        var held = segment
        held.holds = [Self.hold("h", after: "r", 1_000_000, .freeze)]
        let again = try JSONDecoder().decode(CutSegment.self, from: try ShootStore.encoder().encode(held))
        XCTAssertEqual(again.holds, held.holds)
        XCTAssertEqual(again.holds[0].afterRangeId, "s1-p:r")
        XCTAssertNoThrow(try held.validate())
        held.holds[0].afterRangeId = nil
        XCTAssertThrowsError(try held.validate(), "a segment's hold follows a range")
    }

    func testABlackHoldIsAGapAndTheClipsAfterItMoveLater() throws {
        let plain = try HandoffVideoTests.build(Self.video(holds: []))
        let handoff = try HandoffVideoTests.build(Self.video(holds: [Self.hold("h", after: "s1-p-r0", 2_000_000)]))
        let before = try XCTUnwrap(plain.segmentProject("01 Intro")?.sequence.spine)
        let spine = try XCTUnwrap(handoff.segmentProject("01 Intro")?.sequence.spine)
        XCTAssertEqual(before.count, 2)
        XCTAssertEqual(spine.map(\.isGap), [false, true, false])
        XCTAssertEqual(spine[1].gapName, "Hold")
        XCTAssertEqual(Self.time(spine[1].offset), Self.time(before[1].offset))
        XCTAssertEqual(Self.time(spine[1].duration), RationalTime(num: 2, den: 1))
        XCTAssertEqual(Self.time(spine[2].offset), Self.time(before[1].offset)!.adding(RationalTime(num: 2, den: 1)))
        XCTAssertEqual(spine[2].start, before[1].start, "the same frames of the clip, later")
        XCTAssertNil(spine[1].connected, "black: nothing over it")
        XCTAssertTrue(FCPXMLWriter.render(handoff).contains("<gap name=\"Hold\""))
    }

    func testAFreezeHoldIsItsFrameAsAStillOverItsGap() throws {
        let frame = HandoffVideoTests.folder.appendingPathComponent("CutGood Media/Holds/A001 3966667.png")
        let video = Self.video(holds: [Self.hold("f", after: "s1-p-r1", 1_500_000, .freeze), Self.hold("g", after: "s1-p-r0", 1_000_000, .freeze)],
                               frames: ["f": .init(file: frame, width: 1920, height: 1080)])
        let handoff = try HandoffVideoTests.build(video)
        let spine = try XCTUnwrap(handoff.segmentProject("01 Intro")?.sequence.spine)
        XCTAssertEqual(spine.map(\.isGap), [false, true, false, true])
        let still = try XCTUnwrap(spine[3].connected?.first)
        XCTAssertEqual(still.kind, .still)
        XCTAssertEqual(still.lane, 1)
        XCTAssertEqual(still.offset, "0s")
        XCTAssertEqual(Self.time(still.duration), RationalTime(num: 3, den: 2))
        let asset = try XCTUnwrap(handoff.assets.first { $0.id == still.ref })
        XCTAssertTrue(asset.isStill)
        XCTAssertEqual(asset.relativePath, "CutGood Media/Holds/A001 3966667.png")
        XCTAssertNil(spine[1].connected, "a freeze with no frame made goes as black")
        XCTAssertTrue(handoff.notes.contains { $0.text.contains("freeze frame") })
        XCTAssertTrue(FCPXMLWriter.render(handoff).contains("<video ref=\"\(asset.id)\""))
    }
}
