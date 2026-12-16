import XCTest
@testable import CutGoodCore

/// The video's segments to Final Cut (segments 2026-10-07; VIDEO_PROJECT_PHASE5_7.md WP 5.1 before it):
/// a project per block in board order and no compounds, a voiceover a gap with its pieces in a storyline
/// under it and its overlay on the gap's frames, a section's overlay on its camera clips, and a video
/// with no footage.
final class HandoffVideoTests: XCTestCase {
    static let folder = URL(fileURLWithPath: "/Volumes/SHOOT-3/Shoot")
    static let generatedAt = Date(timeIntervalSince1970: 1_790_000_000)   // 2026-09-21T14:13:20Z
    static let media = folder.appendingPathComponent("CutGood Media", isDirectory: true)

    /// Over the voiceover of `HandoffBuilderTests.voiceoverFixture` (four pieces, 11.7 s of cut), as the
    /// send names them: everything collected into the video folder's `CutGood Media/`.
    static func overlay(folder: URL = folder) -> [HandoffOverlayItem] {
        let media = folder.appendingPathComponent("CutGood Media", isDirectory: true)
        var items = HandoffOverlayTests.overlay()
        items[0].file = media.appendingPathComponent("Overlay/arch & sky 0a1b2c3d4e5f.mp4")
        items[1].file = media.appendingPathComponent("Overlay/photo 5f4e3d2c1b0a.jpg")
        items[2].file = media.appendingPathComponent("Animations/Passengers v2 9e8d7c6b5a41.mov")
        return items
    }

    /// The fixture shoot's cut, board order: 01 Intro (on camera), 02 Why this route (the voiceover,
    /// with overlay), 03 Gate (a sponsor read, section s2), 04 Boarding (on camera).
    static func video(overlay: [HandoffOverlayItem]? = nil, format: VideoFormat = .youTube, folder: URL = folder) -> HandoffVideo {
        let overlay = overlay ?? Self.overlay(folder: folder)
        let media = folder.appendingPathComponent("CutGood Media", isDirectory: true)
        let fixture = HandoffBuilderTests.voiceoverFixture(root: folder)
        var voiceover = fixture.voiceovers[0]
        let recordings = media.appendingPathComponent("Voiceover", isDirectory: true)
        voiceover.recordings[0].file = recordings.appendingPathComponent("Recording 1 3fa2b9c1d0e4.wav")
        voiceover.recordings[1].file = recordings.appendingPathComponent("Recording 2 77aa11bb22cc.wav")
        voiceover.recordings[0].name = "VO 1"; voiceover.recordings[1].name = "VO 2"
        voiceover.number = 2
        voiceover.overlay = overlay
        let footage = HandoffVideo.Footage(shoot: fixture.shoot, cut: fixture.cut, mediaStatus: { .available(folder.appendingPathComponent($0.relativePath)) })
        return HandoffVideo(name: "Qantas A380", format: format, folder: folder, footage: footage, blocks: [
            .section(.init(id: "b1", number: 1, title: "Intro", segmentIds: ["s1"])),
            .voiceover(voiceover),
            .section(.init(id: "b3", number: 3, title: "Gate", kind: .sponsorRead, segmentIds: ["s2"])),
            .section(.init(id: "b4", number: 4, title: "Boarding", segmentIds: ["s4"])),
        ])
    }

    static let options = HandoffOptions.video(name: "Qantas A380", sentAt: generatedAt, timeZone: TimeZone(identifier: "UTC")!)

    static func build(_ video: HandoffVideo = video(), options: HandoffOptions = options) throws -> Handoff {
        try Handoff.makeVideo(video, options: options, generator: "cutgood-mac/1.0.0", generatedAt: generatedAt)
    }

    /// The `video` pair in `tests/conformance/handoff-v1/`: the builder's document and its FCPXML.
    func testTheVideoGolden() throws {
        let handoff = try Self.build()
        let dir = FCPXMLTests.goldenDirectory
        let jsonURL = dir.appendingPathComponent("video.handoff.json"), xmlURL = dir.appendingPathComponent("video.expected.fcpxml")
        guard let json = try? Data(contentsOf: jsonURL), let xml = try? String(contentsOf: xmlURL, encoding: .utf8) else {
            let tmp = FileManager.default.temporaryDirectory
            try handoff.encoded().write(to: tmp.appendingPathComponent("video.handoff.json"))
            try FCPXMLWriter.render(handoff).write(to: tmp.appendingPathComponent("video.expected.fcpxml"), atomically: true, encoding: .utf8)
            return XCTFail("Golden missing; candidates written to \(tmp.path)")
        }
        XCTAssertEqual(try Handoff.decode(json), handoff, "The builder no longer produces the golden document.")
        XCTAssertEqual(FCPXMLWriter.render(handoff), xml)
    }

    /// The fix for "The item is not on an edit frame boundary", without a compound: every overlay item
    /// hangs off the gap that holds the voiceover, which starts on frame 0 at its own time 0, so its
    /// offset is whole frames in its parent's time and the project's. The pieces, under the gap, still
    /// start on their samples, each connected on its own so it moves without the others.
    func testOverlayIsConnectedOnWholeFramesOfTheGapAndTheSoundStaysOnItsSamples() throws {
        let handoff = try Self.build()
        let plain = try HandoffBuilderTests.buildVoiceovers(root: Self.folder)
        let project = try XCTUnwrap(handoff.segmentProject("02 Why this route"))
        XCTAssertEqual(project.sequence.spine.count, 1)
        let holder = project.sequence.spine[0]
        XCTAssertTrue(holder.isGap)
        XCTAssertEqual([holder.gapName, holder.offset, holder.start, holder.duration], ["02 Why this route", "0s", "0s", "354/30s"])
        let voice = try XCTUnwrap(holder.storylines?.first)
        XCTAssertEqual(holder.storylines?.count, 1)
        XCTAssertEqual(voice.lane, -1, "under the gap")
        XCTAssertEqual(voice.offset, "0s")
        XCTAssertEqual(voice.name, "Voice")
        XCTAssertEqual(voice.loose, true, "each piece its own clip")
        XCTAssertEqual(voice.spine.map(\.start), plain.takes[2].sequence.spine.map(\.start), "the pieces are the sections export's, on the sample")
        XCTAssertEqual(voice.spine.map(\.duration), plain.takes[2].sequence.spine.map(\.duration))
        XCTAssertEqual(voice.spine.map(\.offset), plain.takes[2].sequence.spine.map(\.offset), "back to back from the storyline's 0s")
        XCTAssertTrue(voice.spine.allSatisfy { $0.connected == nil && $0.markers.isEmpty }, "nothing hangs off a piece")
        let frame = RationalTime(num: 1, den: 30)
        let items = try XCTUnwrap(holder.connected)
        XCTAssertEqual(items.map(\.name), ["B001 · Arch closing", "B002 · Photo", "B003 · Passengers by year", "Map: Route"])
        for item in items {
            XCTAssertTrue(try XCTUnwrap(RationalTime(fcpxml: item.offset)).isMultiple(of: frame), "\(item.name) at \(item.offset)")
            XCTAssertTrue(try XCTUnwrap(RationalTime(fcpxml: item.duration)).isMultiple(of: frame))
        }
        XCTAssertEqual(holder.markers.map(\.value), ["B001", "B002", "B003", "B004"])
        XCTAssertEqual(holder.markers.map(\.start), items.map(\.offset))
        let xml = FCPXMLWriter.render(handoff)
        XCTAssertTrue(xml.contains("<gap name=\"02 Why this route\" offset=\"0s\" start=\"0s\" duration=\"354/30s\">"), xml)
        XCTAssertFalse(xml.contains("<spine lane=\"-1\""), "no storyline: the pieces move one by one")
        XCTAssertTrue(xml.contains("<asset-clip ref=\"r5\" lane=\"-1\" offset=\"0s\" name=\"VO 1\" start=\"2400/48000s\" duration=\"153/30s\""), xml)
        XCTAssertTrue(xml.contains("<asset-clip ref=\"r5\" lane=\"-1\" offset=\"153/30s\" name=\"VO 1\" start=\"357921/48000s\""), xml)

        // On its words: the compound frame its start's words are in, through the pieces. The sections
        // export put the same items on the same compound frames, as offsets into their pieces.
        let map = try XCTUnwrap(Self.voiceoverMap())
        let planned = OverlayAnchor.plan(map: map, items: Self.overlay().map { TimeIntervalUs(startUs: $0.startUs, endUs: $0.endUs) })
        XCTAssertEqual(items.map(\.offset), planned.map { FrameRate.timeString(frames: $0.startFrames, rate: HandoffVideo.rate) })
        XCTAssertEqual(items.map(\.offset), ["15/30s", "96/30s", "180/30s", "287/30s"])
        let sections = try HandoffOverlayTests.build().takes[2].sequence.spine
        var sectionFrames: [Int64] = []
        for piece in sections {
            let pieceOffset = RationalTime(fcpxml: piece.offset)!, pieceStart = RationalTime(fcpxml: piece.start)!
            for item in piece.connected ?? [] {
                let at = RationalTime(fcpxml: item.offset)!.seconds - pieceStart.seconds + pieceOffset.seconds
                sectionFrames.append(Int64((at * 30).rounded()))
            }
        }
        XCTAssertEqual(sectionFrames, planned.map(\.startFrames), "the same compound frames as before")
    }

    static func voiceoverMap() -> HandoffTimeMap? {
        let voiceover = video().blocks.compactMap { if case .voiceover(let v) = $0 { v } else { nil } }[0]
        return Handoff.voiceoverCompound(voiceover, rate: HandoffVideo.rate, role: "dialogue", asset: { _, _ in "r1" })?.map
    }

    /// B-roll over a sponsor read's second second (its section's one range, 2–5 s of A002).
    static func withSponsorOverlay(_ video: HandoffVideo) -> HandoffVideo {
        var video = video
        let found = HandoffOverlayItem(id: "B010", kind: .footage, startUs: 1_000_000, endUs: 2_000_000,
                                       file: video.folder.appendingPathComponent("CutGood Media/B-roll/wing 0a0a0a0a0a0a.mov"),
                                       media: .init(width: 1920, height: 1080, rate: RationalRate(num: 24_000, den: 1001), frames: 480),
                                       label: "B010 · Wing", beatId: "B010")
        guard case .section(var read) = video.blocks[2] else { return video }
        read.overlay = [found]
        video.blocks[2] = .section(read)
        return video
    }

    func testOverlayOnASponsorReadHangsOffItsCameraClipThroughItsRanges() throws {
        let handoff = try Self.build(Self.withSponsorOverlay(Self.video(overlay: [])))
        XCTAssertNil(handoff.effects)
        let voice = try XCTUnwrap(handoff.segmentProject("02 Why this route")?.sequence.spine.first)
        XCTAssertNil(voice.connected, "a voiceover with no overlay is its gap and its voice")
        XCTAssertEqual(voice.storylines?.count, 1)
        let spine = try XCTUnwrap(handoff.segmentProject("03 Gate")).sequence.spine
        XCTAssertEqual(spine.map(\.start), ["60/30s"], "the picture itself is the section's, on the main storyline")
        // A second into the read: its in point and a second, in the camera clip's own time.
        XCTAssertEqual(spine[0].connected?.map(\.offset), ["90/30s"])
        XCTAssertEqual(spine[0].connected?.map(\.duration), ["30/30s"])
        XCTAssertEqual(spine[0].connected?.map(\.lane), [1])
        XCTAssertEqual(spine[0].markers.filter { $0.value == "B010" }.map(\.start), ["90/30s"], "its beat's marker with it")
        XCTAssertEqual(handoff.assets.last?.clipId, "findgood:B010")
        XCTAssertNoThrow(try handoff.validate())
    }

    /// Final Cut's sidebar: a collection per block holding its footage's ranges and its overlay
    /// files, a file used under two blocks in both, all inside a few folders; an edits-only send
    /// leaves the first send's folders alone.
    func testEachBlockIsOneCollectionInsideTheSidebarFolders() throws {
        var video = Self.withSponsorOverlay(Self.video())
        // The sponsor read's B-roll is the file the voiceover's first item already uses.
        guard case .section(var read) = video.blocks[2], case .voiceover(let voiceover) = video.blocks[1] else { return XCTFail() }
        read.overlay[0].file = voiceover.overlay[0].file
        read.overlay[0].media = voiceover.overlay[0].media
        video.blocks[2] = .section(read)
        let handoff = try Self.build(video)
        let shared = try XCTUnwrap(handoff.assets.first { $0.src.contains("arch") })
        XCTAssertEqual(shared.keywords.map(\.value), ["02 Why this route", "03 Gate"])
        XCTAssertEqual(handoff.collections?.map(\.name), ["Segments", "Kind", "Camera"])
        XCTAssertEqual(handoff.collections?.first?.keywords, ["01 Intro", "02 Why this route", "03 Gate", "04 Boarding"],
                       "the footage's ranges are named as the blocks, so they share a collection with the overlay")
        let xml = FCPXMLWriter.render(handoff)
        XCTAssertTrue(xml.contains("<collection-folder name=\"Segments\">\n        <keyword-collection name=\"01 Intro\"/>"), xml)

        let editsOnly = try Self.build(video, options: HandoffOptions.video(name: "Qantas A380", sentAt: Self.generatedAt, editsOnly: true))
        XCTAssertFalse(FCPXMLWriter.render(editsOnly).contains("collection-folder"))

        var twice = handoff
        twice.collections = [HandoffCollectionFolder(name: "Kind", keywords: ["B-roll"]), HandoffCollectionFolder(name: "Subject", keywords: ["B-roll"])]
        XCTAssertThrowsError(try twice.validate(), "a keyword in two folders")
    }

    func testAVideoWithNoFootageIsItsVoiceoversAtThirtyInItsShape() throws {
        var video = Self.video(format: VideoFormat(name: "Shorts", aspectWidth: 9, aspectHeight: 16))
        video.footage = nil
        video.folder = URL(fileURLWithPath: "/Volumes/Travel/Voiceover only")
        video.blocks = video.blocks.filter { if case .voiceover = $0 { true } else { false } }
        let handoff = try Self.build(video)
        // The project's format, the recordings, then the overlay's: the animation at 30 fps has a
        // format of its own, as there is no camera file's to share.
        XCTAssertEqual(handoff.formats.map(\.id), ["r1", "r4", "r6", "r8"])
        XCTAssertEqual(handoff.formats[0], HandoffFormat(id: "r1", width: 1080, height: 1920, frameDuration: "1/30s", name: "FFVideoFormat1080x1920p30",
                                                         colorSpace: HandoffFormat.rec709))
        XCTAssertEqual(handoff.assets.map(\.id), ["r2", "r3", "r5", "r7", "r9"])
        XCTAssertEqual(handoff.assets.map(\.name).prefix(2), ["VO 1", "VO 2"], "named as their takes")
        XCTAssertEqual(handoff.assets[0].relativePath, "/Volumes/SHOOT-3/Shoot/CutGood Media/Voiceover/Recording 1 3fa2b9c1d0e4.wav",
                       "outside the folder: absolute")
        XCTAssertNil(handoff.assets[0].volumeUUID)
        XCTAssertEqual(handoff.projects?.map(\.name), ["02 Why this route · 2026-09-21 14.13"])
        XCTAssertTrue(handoff.notes.isEmpty)
        XCTAssertNoThrow(try XMLDocument(xmlString: FCPXMLWriter.render(handoff)))
    }

    /// A 4K shoot makes 4K projects, so Final Cut shares the video at the camera's size (Simon,
    /// 2026-10-11: every project was 1920×1080 over 4K footage); a vertical one is 2160×3840.
    func testFourKFootageMakesFourKProjects() throws {
        func fourK(_ format: VideoFormat) -> HandoffVideo {
            var video = Self.video(format: format)
            for index in video.footage!.shoot.clips.indices {
                video.footage!.shoot.clips[index].source?.width = 3840
                video.footage!.shoot.clips[index].source?.height = 2160
            }
            return video
        }
        let handoff = try Self.build(fourK(.youTube))
        XCTAssertEqual(handoff.formats.prefix(2).map(\.name), ["FFVideoFormat3840x2160p30", "FFVideoFormat3840x2160p30"])
        XCTAssertEqual([handoff.formats[1].width, handoff.formats[1].height], [3840, 2160])
        XCTAssertTrue(try XCTUnwrap(handoff.projects).allSatisfy { $0.sequence.formatId == "r2" })
        XCTAssertNoThrow(try XMLDocument(xmlString: FCPXMLWriter.render(handoff)))

        let vertical = try Self.build(fourK(VideoFormat(name: "Shorts", aspectWidth: 9, aspectHeight: 16)))
        let project = try XCTUnwrap(vertical.formats.first { $0.colorSpace == HandoffFormat.rec709 })
        XCTAssertEqual([project.width, project.height], [2160, 3840])
        XCTAssertEqual(project.name, "FFVideoFormat2160x3840p30")
    }

    func testTheShapeOfEachVideoType() {
        func size(_ w: Int, _ h: Int) -> [Int] { let s = VideoFormat(name: "T", aspectWidth: w, aspectHeight: h).sequenceSize; return [s.width, s.height] }
        XCTAssertEqual(size(16, 9), [1920, 1080])
        XCTAssertEqual(size(9, 16), [1080, 1920])
        XCTAssertEqual(size(1, 1), [1080, 1080])
        XCTAssertEqual(size(4, 5), [1080, 1350])
        XCTAssertEqual(size(21, 9), [2520, 1080])
        let wide = VideoFormat.youTube.sequenceSize(shortSide: 2160)
        XCTAssertEqual([wide.width, wide.height], [3840, 2160])
    }

    /// "Edits only": a second send into the same event brings the projects, not the event's clips again.
    func testEditsOnlyLeavesOutTheEventsClips() throws {
        let editsOnly = HandoffOptions.video(name: "Qantas A380", sentAt: Self.generatedAt.addingTimeInterval(3600), timeZone: TimeZone(identifier: "UTC")!,
                                             editsOnly: true)
        let handoff = try Self.build(options: editsOnly)
        XCTAssertEqual(handoff.options.projectName, "Qantas A380 2026-09-21 15.13")
        let xml = FCPXMLWriter.render(handoff)
        let event = String(xml[xml.range(of: "<event")!.lowerBound..<xml.range(of: "<project")!.lowerBound])
        XCTAssertFalse(event.contains("<asset-clip ref="), "no clip of a file in the event, only in the projects")
        XCTAssertTrue(xml.contains("<asset id=\"r3\""), "the files are still the project's resources, matched to the event's on import")
        // Its projects carry the time, so none is named as the first send's.
        XCTAssertTrue(xml.contains("<project name=\"02 Why this route · 2026-09-21 15.13\">"))
        XCTAssertEqual(handoff.projects?.map(\.name), ["01 Intro · 2026-09-21 15.13", "02 Why this route · 2026-09-21 15.13", "03 Gate · 2026-09-21 15.13",
                                                       "04 Boarding · 2026-09-21 15.13"])
        XCTAssertEqual(try Handoff.decode(try handoff.encoded()).options.compoundSuffix, " · 2026-09-21 15.13")
        XCTAssertEqual(Self.options.compoundSuffix, " · 2026-09-21 14.13", "the first send's are dated too")
    }

    func testAConnectedItemOffTheGapsFramesDoesNotValidate() throws {
        var handoff = try Self.build()
        handoff.projects![1].sequence.spine[0].connected![0].offset = "24000/48000s"
        XCTAssertNoThrow(try handoff.validate(), "half a second is a frame")
        handoff.projects![1].sequence.spine[0].connected![0].offset = "24001/48000s"
        XCTAssertThrowsError(try handoff.validate())
        var withCompound = try Self.build()
        withCompound.takes = [HandoffTake(id: "r99", segmentId: "b1", name: "01 Intro", sequence: withCompound.projects![0].sequence)]
        XCTAssertThrowsError(try withCompound.validate(), "a segments' send has no compounds")
        var roles = try Self.build()
        roles.assets[0].audioRole = "music"
        XCTAssertNoThrow(try roles.validate(), "music is a role (a montage's, Phase 7.4)")
        roles.assets[0].audioRole = "titles"
        XCTAssertThrowsError(try roles.validate())
    }
}

extension Handoff {
    /// The send's project for the block labelled `block` (`04 Take-off`): its name is the block's and
    /// the send's date.
    func segmentProject(_ block: String) -> HandoffProject? {
        projects?.first { $0.name == block || $0.name.hasPrefix("\(block) · ") }
    }
}
