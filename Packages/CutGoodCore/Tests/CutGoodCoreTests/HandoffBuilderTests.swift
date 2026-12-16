import XCTest
@testable import CutGoodCore

/// WP-05 (the builder) and the Core half of WP-16 (project spine, options, rewrite for
/// this Mac), over a fixture shoot and cut defined here. The builder's output for the
/// fixture is the `rough-cut-two-segments` golden.
final class HandoffBuilderTests: XCTestCase {
    private static let ntsc30 = RationalRate(num: 30_000, den: 1_001)
    private static let ntsc24 = RationalRate(num: 24_000, den: 1_001)
    private static let root = URL(fileURLWithPath: "/Volumes/SHOOT-1/Flight 2026-09")
    private static let generatedAt = Date(timeIntervalSince1970: 1_790_000_000)   // 2026-09-21T14:13:20Z

    // MARK: Fixture

    private static func source(_ id: String, _ path: String, fp: Character, seconds: Double, rate: RationalRate, width: Int = 1920, height: Int = 1080,
                               timecode: String? = nil, audio: (hz: Int, channels: Int)? = (48_000, 2), vfr: Bool = false) -> ReferencedSource {
        let durationUs = Int64(seconds * 1_000_000)
        return ReferencedSource(id: id, relativePath: path, byteSize: 1_000_000, fingerprint: String(repeating: fp, count: 64), durationUs: durationUs,
                                frameRate: rate, isVariableFrameRate: vfr, width: width, height: height,
                                timecodeStart: timecode.flatMap { FrameRate.parseTimecode($0, rate: rate) },
                                audio: audio.map { AudioLayout(sampleRateHz: $0.hz, channels: $0.channels, startUs: 0, durationUs: durationUs) },
                                probedAt: Date(timeIntervalSince1970: 1_789_000_000))
    }

    private static func clip(_ id: String, camera: String, _ source: ReferencedSource?, path: String? = nil, kind: ClipKind?, minute: Double) -> ShootClip {
        let relativePath = source?.relativePath ?? path!
        return ShootClip(id: id, cameraId: camera, relativePath: relativePath, filename: String(relativePath.split(separator: "/").last!),
                         byteSize: 1_000_000, modifiedAt: Date(timeIntervalSince1970: 1_789_000_000 + minute * 60), source: source,
                         classification: kind.map { ClipClassification(kind: $0, confidence: 0.9, provisional: false,
                                                                       signals: ClassificationSignals(hasAudio: true, durationUs: 1), thresholdsVersion: "t1") })
    }

    static func shoot() -> Shoot {
        let a1 = source("src-a1", "A-Cam/A001C004.mov", fp: "a", seconds: 20, rate: ntsc30, timecode: "10:00:00:00")
        let a2 = source("src-a2", "A-Cam/A001C005.mov", fp: "b", seconds: 15, rate: ntsc30, audio: (48_000, 1))
        let a3 = source("src-a3", "A-Cam/A001C006.mov", fp: "c", seconds: 10, rate: ntsc30)
        let b1 = source("src-b1", "B-Cam/C0042 wide & tail.MP4", fp: "d", seconds: 12, rate: ntsc24, width: 3840, height: 2160, audio: nil, vfr: true)
        let b2 = source("src-b2", "B-Cam/C0043.MP4", fp: "e", seconds: 8, rate: ntsc24, width: 3840, height: 2160, audio: nil)
        return Shoot(shootId: UUID(uuidString: "0B1E0000-0000-4000-8000-000000000001")!, name: "Flight 2026-09",
                     root: ShootRoot(volumeUUID: "6F1B2C3D-0000-4000-8000-00000000A001", volumeName: "SHOOT-1", rootPathHint: root.path),
                     cameras: [CameraGroup(id: "cam-b", name: "B-Cam", relativePath: "B-Cam", sortOrder: 1),
                               CameraGroup(id: "cam-a", name: "A-Cam", relativePath: "A-Cam", sortOrder: 0)],
                     clips: [clip("b1", camera: "cam-b", b1, kind: .bRoll, minute: 1),
                             clip("a2", camera: "cam-a", a2, kind: .talkingToCamera, minute: 5),
                             clip("a1", camera: "cam-a", a1, kind: .talkingToCamera, minute: 9),
                             clip("a3", camera: "cam-a", a3, kind: .talkingOffCamera, minute: 7),
                             clip("b2", camera: "cam-b", b2, kind: .bRoll, minute: 2),
                             clip("b3", camera: "cam-b", nil, path: "B-Cam/C0044.MP4", kind: nil, minute: 3)],
                     thresholdsVersion: "t1")
    }

    private static func placement(_ id: String, _ clip: ShootClip, _ ranges: [(Double, Double)]) -> CutSegmentClip {
        let source = clip.source!
        return CutSegmentClip(id: id, clipId: clip.id, edit: EditDocument(ranges: ranges.enumerated().map { index, range in
            SourceRange(id: "\(id)-r\(index)", assetId: source.id, sourceSha256: source.fingerprint, sourceDurationUs: source.durationUs,
                        startUs: Int64(range.0 * 1_000_000), endUs: Int64(range.1 * 1_000_000))
        }))
    }

    static func cut(_ shoot: Shoot) -> CutAssembly {
        let c = { shoot.clip($0)! }
        return CutAssembly(id: "cut-1", name: "Rough cut", segments: [
            CutSegment(id: "seg-1", title: "Pre-boarding", ordering: .manual, clips: [
                placement("p1", c("a1"), [(1.0, 4.0), (6.0, 9.0)]),
                placement("p2", c("b1"), [(0, 5.0)]),
            ]),
            CutSegment(id: "seg-2", title: "Boarding", ordering: .manual, clips: [
                placement("p3", c("a2"), [(2.0, 6.0)]),
                placement("p4", c("a1"), [(12.0, 14.0)]),
                placement("p5", c("b2"), [(0, 3.0)]),       // offline: skipped
            ]),
        ])
    }

    private static func word(_ id: String, _ text: String, _ start: Double, _ end: Double) -> TranscriptWord {
        TranscriptWord(id: id, text: text, startUs: Int64(start * 1_000_000), endUs: Int64(end * 1_000_000), sourceIndex: 0)
    }

    static func words(_ clipId: String) -> [TranscriptWord]? {
        switch clipId {
        case "a1": return [word("w1", "Morning.", 1.2, 1.6), word("w2", "We're", 6.1, 6.3), word("w3", "at", 6.3, 6.4), word("w4", "the", 6.4, 6.5),
                           word("w5", "gate", 6.5, 6.8), word("w6", "&", 6.8, 6.9), word("w7", "it's", 6.9, 7.1), word("w8", "\"quiet\".", 7.1, 7.6)]
        case "a2": return [word("x1", "Boarding", 2.5, 2.9), word("x2", "now!", 2.9, 3.2)]
        default: return nil
        }
    }

    static func status(_ clip: ShootClip) -> ClipMediaStatus {
        switch clip.id {
        case "a3": return .changed("A001C006.mov has changed since it was catalogued. It is not the same file; CutGood will not use it in its place.")
        case "b2": return .offline
        case "b3": return .unprobed
        default: return .available(root.appendingPathComponent(clip.relativePath))
        }
    }

    static func build(root: URL = root, cut: CutAssembly?? = .none, options: HandoffOptions = HandoffOptions(shootName: "Flight 2026-09"),
                      words: (String) -> [TranscriptWord]? = words) throws -> Handoff {
        let shoot = shoot()
        let theCut: CutAssembly? = cut ?? Self.cut(shoot)
        return try Handoff.make(shoot: shoot, root: root, cut: theCut, options: options, words: words, mediaStatus: status,
                                generator: "cutgood-mac/1.0.0", generatedAt: generatedAt)
    }

    // MARK: Golden

    func testRoughCutTwoSegmentsGolden() throws {
        let handoff = try Self.build()
        let dir = FCPXMLTests.goldenDirectory
        let jsonURL = dir.appendingPathComponent("rough-cut-two-segments.handoff.json"), xmlURL = dir.appendingPathComponent("rough-cut-two-segments.expected.fcpxml")
        guard let json = try? Data(contentsOf: jsonURL), let xml = try? String(contentsOf: xmlURL, encoding: .utf8) else {
            let tmp = FileManager.default.temporaryDirectory
            try handoff.encoded().write(to: tmp.appendingPathComponent("rough-cut-two-segments.handoff.json"))
            try FCPXMLWriter.render(handoff).write(to: tmp.appendingPathComponent("rough-cut-two-segments.expected.fcpxml"), atomically: true, encoding: .utf8)
            return XCTFail("Golden missing; candidates written to \(tmp.path)")
        }
        XCTAssertEqual(try Handoff.decode(json), handoff, "The builder no longer produces the golden document.")
        XCTAssertEqual(FCPXMLWriter.render(handoff), xml)
    }

    // MARK: WP-05

    func testFormatsPerSizeAndRateAndSequenceFollowsMostOfTheCut() throws {
        let handoff = try Self.build()
        XCTAssertEqual(handoff.formats, [HandoffFormat(id: "r1", width: 1920, height: 1080, frameDuration: "1001/30000s", name: "FFVideoFormat1080p2997"),
                                         HandoffFormat(id: "r2", width: 3840, height: 2160, frameDuration: "1001/24000s", name: "FFVideoFormat3840x2160p2398"),
                                         HandoffFormat(id: "r3", width: 1920, height: 1080, frameDuration: "1001/30000s", name: "FFVideoFormat1080p2997",
                                                       colorSpace: HandoffFormat.rec709)])
        XCTAssertEqual(handoff.sequence?.formatId, "r3", "the sequence has its own Rec. 709 format")
        XCTAssertEqual(handoff.assets.map(\.id), ["r4", "r5", "r6"])
        XCTAssertTrue(FCPXMLWriter.render(handoff).contains("<format id=\"r3\" name=\"FFVideoFormat1080p2997\" frameDuration=\"1001/30000s\" width=\"1920\" height=\"1080\" colorSpace=\"1-1-1 (Rec. 709)\"/>"))

        // A square master keeps its own unnamed format; as the most common size here (tied, and first)
        // the sequence is its 16:9 preset, never DCI 2K.
        var shoot = Self.shoot()
        let index = shoot.clips.firstIndex { $0.id == "a2" }!
        shoot.clips[index].source!.width = 3840; shoot.clips[index].source!.height = 3840
        var cut = Self.cut(shoot)
        cut.segments[0].clips.insert(Self.placement("p0", shoot.clip("a2")!, [(0, 1.0)]), at: 0)
        let square = try Handoff.make(shoot: shoot, root: Self.root, cut: cut, options: HandoffOptions(shootName: "S"), words: { _ in nil },
                                      mediaStatus: Self.status, generator: "g", generatedAt: Self.generatedAt)
        XCTAssertEqual(square.formats.map { "\($0.width)x\($0.height) \($0.name ?? "-")" },
                       ["1920x1080 FFVideoFormat1080p2997", "3840x3840 -", "3840x2160 FFVideoFormat3840x2160p2398", "3840x2160 FFVideoFormat3840x2160p2997"])
        XCTAssertEqual(square.sequence?.formatId, "r4")
        XCTAssertEqual(HandoffReport(square).sequenceFormat, "FFVideoFormat3840x2160p2997")

        // A 1080×1080 action-camera square makes a 1080p project, not 720p.
        shoot.clips[index].source!.width = 1080; shoot.clips[index].source!.height = 1080
        let small = try Handoff.make(shoot: shoot, root: Self.root, cut: cut, options: HandoffOptions(shootName: "S"), words: { _ in nil },
                                     mediaStatus: Self.status, generator: "g", generatedAt: Self.generatedAt)
        XCTAssertEqual(HandoffReport(small).sequenceFormat, "FFVideoFormat1080p2997")
    }

    func testTimecodedClipHasAbsoluteStartsEverywhere() throws {
        let handoff = try Self.build()
        let a1 = try XCTUnwrap(handoff.assets.first { $0.clipId == "a1" })
        // 10:00:00:00 NDF at 29.97 is 1 080 000 frames.
        XCTAssertEqual(a1.start, "1081080000/30000s")
        XCTAssertEqual(a1.keywords.prefix(2).map(\.start), [a1.start, a1.start])
        XCTAssertEqual(a1.keywords.prefix(2).map(\.value), ["Talking to camera", "A-Cam"])
        // Segment spans: 1.0 s floors to frame 29 and 9.0 s to 269; 12.0 s to frame 359.
        XCTAssertEqual(a1.keywords.dropFirst(2).map { "\($0.value) \($0.start) \($0.duration)" },
                       ["Pre-boarding 1081109029/30000s 240240/30000s", "Boarding 1081439359/30000s 60060/30000s"])
        XCTAssertEqual(handoff.sequence?.spine.first?.start, "1081109029/30000s")
        XCTAssertEqual(a1.markers.map(\.start), ["1081115035/30000s", "1081262182/30000s"])
        XCTAssertEqual(a1.markers.map(\.value), ["Morning.", "We're at the gate & it's \"quiet\"."])
        let xml = FCPXMLWriter.render(handoff)
        XCTAssertTrue(xml.contains("<asset-clip ref=\"r4\" name=\"A001C004.mov\" start=\"1081080000/30000s\""), xml)
        XCTAssertTrue(xml.contains("<keyword start=\"1081080000/30000s\" duration=\"599599/30000s\" value=\"Talking to camera\"/>"))
    }

    func testSentenceMarkersAreCappedAt250() throws {
        let many = (0..<300).map { TranscriptWord(id: "m\($0)", text: "Line \($0).", startUs: Int64($0) * 50_000, endUs: Int64($0) * 50_000 + 40_000, sourceIndex: $0) }
        let handoff = try Self.build(words: { $0 == "a1" ? many : nil })
        let a1 = try XCTUnwrap(handoff.assets.first { $0.clipId == "a1" })
        XCTAssertEqual(a1.markers.count, HandoffPlanning.markerCap)
        XCTAssertEqual(a1.markers.last?.value, "Line 249.")
        XCTAssertTrue(handoff.assets.first { $0.clipId == "a2" }!.markers.isEmpty)
    }

    func testClipsWithoutAudioHaveNoRoleOrAudioFields() throws {
        let b1 = try XCTUnwrap(try Self.build().assets.first { $0.clipId == "b1" })
        XCTAssertFalse(b1.hasAudio)
        XCTAssertNil(b1.audioRole); XCTAssertNil(b1.audioRate); XCTAssertNil(b1.audioChannels); XCTAssertNil(b1.audioSources)
        let a2 = try XCTUnwrap(try Self.build().assets.first { $0.clipId == "a2" })
        XCTAssertEqual([a2.audioChannels, a2.audioSources], [1, 1])
        XCTAssertEqual(a2.audioRate, "48k")
        XCTAssertEqual(a2.audioRole, "dialogue.A-Cam")
        let plain = try Self.build(options: HandoffOptions(shootName: "Flight 2026-09", roleStyle: .dialogue))
        XCTAssertEqual(Set(plain.assets.compactMap(\.audioRole) + plain.sequence!.spine.compactMap(\.audioRole)), ["dialogue"])
        XCTAssertTrue(plain.assets.allSatisfy { asset in asset.keywords.contains { $0.value == "A-Cam" || $0.value == "B-Cam" } })
    }

    func testEmptyOrMissingCutGivesAnEventOnlyDocument() throws {
        for cut: CutAssembly? in [nil, CutAssembly(id: "empty"), CutAssembly(id: "blank", segments: [CutSegment(id: "s", title: "Nothing yet")])] {
            let handoff = try Self.build(cut: .some(cut))
            XCTAssertNil(handoff.sequence)
            XCTAssertEqual(handoff.assets.count, 3)
            XCTAssertTrue(handoff.assets.allSatisfy { $0.keywords.count == 2 })
            XCTAssertFalse(FCPXMLWriter.render(handoff).contains("<project"))
            XCTAssertEqual(HandoffReport(handoff).sequenceFormat, nil)
        }
        // A cut that only uses left-out clips is empty too.
        let shoot = Self.shoot()
        let offlineOnly = CutAssembly(id: "off", segments: [CutSegment(id: "s", title: "Gone", clips: [Self.placement("p", shoot.clip("b2")!, [(0, 2)])])])
        XCTAssertNil(try Self.build(cut: .some(offlineOnly)).sequence)
        XCTAssertThrowsError(try Self.build(cut: .some(nil), options: HandoffOptions(shootName: "S", projectOnly: true)))
    }

    // MARK: WP-16

    func testProjectOnlyWritesNoEventClips() throws {
        let handoff = try Self.build(options: HandoffOptions(shootName: "Flight 2026-09", projectOnly: true))
        let xml = FCPXMLWriter.render(handoff)
        XCTAssertFalse(xml.contains("<asset-clip ref=\"r4\" name=\"A001C004.mov\" start="))
        XCTAssertEqual(xml.components(separatedBy: "<asset-clip ").count - 1, 5)
        XCTAssertTrue(HandoffReport(handoff).projectOnly)
    }

    func testSeparateTakesAreIndependentEditableBrowserClips() throws {
        let options = HandoffOptions(shootName: "Flight 2026-09", cutPresentation: .separateTakes)
        let handoff = try Self.build(options: options)
        XCTAssertNil(handoff.sequence)
        XCTAssertEqual(handoff.takes.map(\.name), ["Pre-boarding", "Boarding"])
        XCTAssertEqual(handoff.takes.map { $0.sequence.spine.count }, [3, 2])
        XCTAssertTrue(handoff.takes.allSatisfy { $0.sequence.spine.first?.offset == "0s" })
        XCTAssertEqual(handoff.takes[0].sequence.spine[0].start, handoff.assets[0].keywords[2].start,
                       "The source's absolute timecode must survive inside the compound clip.")
        XCTAssertEqual(Set(handoff.takes.map(\.id)).count, 2)
        XCTAssertEqual(HandoffReport(handoff).takeCount, 2)
        let xml = FCPXMLWriter.render(handoff)
        XCTAssertEqual(xml.components(separatedBy: "<media id=").count - 1, 2)
        XCTAssertEqual(xml.components(separatedBy: "<ref-clip ref=").count - 1, 2)
        XCTAssertFalse(xml.contains("<project"))
        XCTAssertEqual(try Handoff.decode(handoff.encoded()), handoff)
        let projectOnly = try Self.build(options: HandoffOptions(shootName: "Flight 2026-09", projectOnly: true, cutPresentation: .separateTakes))
        let editXML = FCPXMLWriter.render(projectOnly)
        XCTAssertEqual(editXML.components(separatedBy: "<ref-clip ref=").count - 1, 2)
        XCTAssertEqual(editXML.components(separatedBy: "<asset-clip ref=").count - 1, 5)
    }

    func testPreferredExportKeepsOneAlternativeAndStandaloneTake() throws {
        let shoot = Self.shoot()
        var cut = Self.cut(shoot)
        cut.segments[0].takeGroupID = "pricing"
        cut.segments[1].takeGroupID = "pricing"
        cut.segments[1].isPreferredTake = true
        let third = CutSegment(id: "reaction", title: "Window reaction", clips: [Self.placement("reaction-p", shoot.clip("a1")!, [(15, 18)])],
                               isPreferredTake: true)
        cut.segments.append(third)
        let options = HandoffOptions(shootName: "Flight 2026-09", cutPresentation: .preferredTakes)
        let handoff = try Self.build(cut: .some(cut), options: options)
        XCTAssertEqual(handoff.takes.map(\.segmentId), ["seg-2", "reaction"])
        cut.segments[1].isPreferredTake = false
        cut.segments[2].isPreferredTake = false
        XCTAssertEqual(try Self.build(cut: .some(cut), options: options).takes.map(\.segmentId), ["seg-1", "reaction"],
                       "nothing chosen: each part's first take is the one in the edit, as the timeline plays it")
    }

    func testCombinedAndSectionExportsUseTheTakesInTheEdit() throws {
        let shoot = Self.shoot()
        let c = { shoot.clip($0)! }
        func take(_ id: String, _ section: String, _ group: String, _ clip: String, _ range: (Double, Double), preferred: Bool = false) -> CutSegment {
            CutSegment(id: id, title: "\(group) · \(id)", clips: [Self.placement("\(id)-p", c(clip), [range])], takeGroupID: "section-\(section.filter(\.isLetter)):\(group)",
                       sceneTitle: section, isPreferredTake: preferred)
        }
        let cut = CutAssembly(id: "cut", name: "Sections", segments: [
            take("w1", "01 Intro", "welcome", "a1", (1, 3)), take("w2", "01 Intro", "welcome", "a1", (4, 6), preferred: true),
            take("p1", "01 Intro", "prices", "a2", (2, 5)),
            take("g1", "02 Gate", "gate", "a1", (12, 14))
        ])
        let clipOf = { (handoff: Handoff) in Dictionary(uniqueKeysWithValues: handoff.assets.map { ($0.id, $0.clipId) }) }

        let combined = try Self.build(cut: .some(cut), options: HandoffOptions(shootName: "S", cutPresentation: .combinedProject))
        let spine = try XCTUnwrap(combined.sequence?.spine)
        XCTAssertEqual(spine.count, 3, "one take per part: the chosen welcome, the prices, the gate — never both welcomes")
        XCTAssertEqual(spine.map { clipOf(combined)[$0.assetId]! }, ["a1", "a2", "a1"])

        let sections = try Self.build(cut: .some(cut), options: HandoffOptions(shootName: "S", cutPresentation: .sections))
        XCTAssertEqual(sections.takes.map(\.name), ["01 Intro", "01 Intro – welcome · w1 (alternative)", "02 Gate"])
        XCTAssertEqual(sections.takes[0].sequence.spine.count, 2, "the section's compound plays its parts in order")
    }

    // MARK: Voiceovers

    /// A video at 30 fps: on-camera sections 01, 02 and 04 from two A-Cam files under `root`, and
    /// voiceover 03 cut from two `say` recordings in the shoot's `exports/Voiceover/`. The lengths
    /// are those of the files the Final Cut import check was made with.
    static func voiceoverFixture(root: URL) -> (shoot: Shoot, cut: CutAssembly, voiceovers: [HandoffVoiceover]) {
        let thirty = RationalRate(num: 30, den: 1)
        let a1 = source("src-1", "A-Cam/A001.mov", fp: "1", seconds: 20, rate: thirty), a2 = source("src-2", "A-Cam/A002.mov", fp: "2", seconds: 15, rate: thirty)
        let clips = [clip("c1", camera: "cam-a", a1, kind: .talkingToCamera, minute: 1), clip("c2", camera: "cam-a", a2, kind: .talkingToCamera, minute: 2)]
        let shoot = Shoot(shootId: UUID(uuidString: "0B1E0000-0000-4000-8000-000000000003")!, name: "Shoot",
                          root: ShootRoot(volumeUUID: "6F1B2C3D-0000-4000-8000-00000000A003", volumeName: "SHOOT-3", rootPathHint: root.path),
                          cameras: [CameraGroup(id: "cam-a", name: "A-Cam", relativePath: "A-Cam", sortOrder: 0)], clips: clips, thresholdsVersion: "t1")
        func section(_ id: String, _ title: String, _ clip: ShootClip, _ range: (Double, Double)) -> CutSegment {
            CutSegment(id: id, title: title, clips: [placement("\(id)-p", clip, [range])], takeGroupID: "section-\(id):\(id)", sceneTitle: title)
        }
        let cut = CutAssembly(id: "cut", name: "Sections", segments: [
            section("s1", "01 Intro", clips[0], (1, 4)), section("s2", "02 Gate", clips[1], (2, 5)), section("s4", "04 Boarding", clips[0], (10, 13)),
        ])
        let folder = root.appendingPathComponent("Shoot.cuttingroom/exports/Voiceover", isDirectory: true)
        let voiceover = HandoffVoiceover(id: "vo-3", number: 3, title: "Why this route", recordings: [
            .init(id: "rec-1", file: folder.appendingPathComponent("Recording 1.wav"), durationUs: 9_577_583, sampleRate: 48_000, channels: 1),
            .init(id: "rec-2", file: folder.appendingPathComponent("Recording 2.wav"), durationUs: 6_795_812, sampleRate: 48_000, channels: 1),
        ], pieces: [
            .init(recordingId: "rec-1", startUs: 50_000, endUs: 5_123_400), .init(recordingId: "rec-1", startUs: 7_456_700, endUs: 9_500_000),
            .init(recordingId: "rec-2", startUs: 300_000, endUs: 2_011_100), .init(recordingId: "rec-2", startUs: 3_900_000, endUs: 6_795_812),
        ])
        return (shoot, cut, [voiceover])
    }

    static func buildVoiceovers(root: URL = URL(fileURLWithPath: "/Volumes/SHOOT-3/Shoot"), voiceovers: [HandoffVoiceover]? = nil,
                                presentation: HandoffOptions.CutPresentation = .sections) throws -> Handoff {
        let fixture = voiceoverFixture(root: root)
        return try Handoff.make(shoot: fixture.shoot, root: root, cut: fixture.cut, voiceovers: voiceovers ?? fixture.voiceovers,
                                options: HandoffOptions(shootName: "Shoot", cutPresentation: presentation), words: { _ in nil },
                                mediaStatus: { .available(root.appendingPathComponent($0.relativePath)) }, generator: "cutgood-mac/1.0.0", generatedAt: generatedAt)
    }

    func testVoiceoverIsACompoundAtItsNumberHoldingEachKeptPieceOfItsRecordings() throws {
        let handoff = try Self.buildVoiceovers()
        XCTAssertEqual(handoff.takes.map(\.name), ["01 Intro", "02 Gate", "03 Why this route", "04 Boarding"])
        XCTAssertEqual(handoff.formats.map(\.frameDuration), ["1/30s", "1/30s"], "the camera files' format, then the 30 fps project's")

        // Both recordings, whole, after the camera files: audio only, no format, lengths in samples.
        let recordings = handoff.assets.filter(\.isVoiceover)
        XCTAssertEqual(handoff.assets.map(\.id), ["r3", "r4", "r5", "r6"])
        XCTAssertEqual(recordings.map(\.id), ["r5", "r6"])
        XCTAssertEqual(recordings.map(\.name), ["Recording 1.wav", "Recording 2.wav"])
        XCTAssertEqual(recordings.map(\.duration), ["459724/48000s", "326199/48000s"])
        XCTAssertEqual(recordings.map(\.clipId), ["voiceover:vo-3/rec-1", "voiceover:vo-3/rec-2"])
        XCTAssertEqual(recordings[0].relativePath, "Shoot.cuttingroom/exports/Voiceover/Recording 1.wav", "from the shoot's root, for Rewrite for this Mac")
        XCTAssertEqual(recordings[0].src, "file:///Volumes/SHOOT-3/Shoot/Shoot.cuttingroom/exports/Voiceover/Recording%201.wav")
        XCTAssertEqual(recordings[0].keywords.map(\.value), ["03 Why this route"])
        for recording in recordings {
            XCTAssertNil(recording.formatId)
            XCTAssertFalse(recording.hasVideo)
            XCTAssertTrue(recording.hasAudio)
            XCTAssertEqual(recording.audioChannels, 1)
            XCTAssertEqual(recording.audioRate, "48k")
            XCTAssertEqual(recording.audioRole, "dialogue.Voiceover")
        }

        // One clip per kept piece, back to back: each starts on its first sample and plays whole
        // frames, rounded up; the last would run past its recording's end, so it starts earlier.
        let take = handoff.takes[2]
        XCTAssertEqual(take.segmentId, "vo-3")
        XCTAssertEqual(take.sequence.formatId, "r2")
        XCTAssertEqual(take.sequence.spine.map(\.assetId), ["r5", "r5", "r6", "r6"])
        XCTAssertEqual(take.sequence.spine.map(\.start), ["2400/48000s", "357921/48000s", "14400/48000s", "186999/48000s"])
        XCTAssertEqual(take.sequence.spine.map(\.duration), ["153/30s", "62/30s", "52/30s", "87/30s"])
        XCTAssertEqual(take.sequence.spine.map(\.offset), ["0s", "153/30s", "215/30s", "267/30s"])
        XCTAssertTrue(take.sequence.spine.allSatisfy { $0.formatId == nil && $0.audioRole == "dialogue.Voiceover" })
        XCTAssertEqual(handoff.takes.map(\.id), ["r7", "r8", "r9", "r10"])

        // It survives the document's JSON, and an audio-only asset writes no format.
        let json = try handoff.encoded()
        XCTAssertEqual(try Handoff.decode(json), handoff)
        let xml = FCPXMLWriter.render(handoff)
        XCTAssertTrue(xml.contains("<asset id=\"r5\" name=\"Recording 1.wav\" start=\"0s\" duration=\"459724/48000s\" hasVideo=\"0\" hasAudio=\"1\" audioSources=\"1\" audioChannels=\"1\" audioRate=\"48k\">"), xml)
    }

    func testNoVoiceoversChangesNothingAndOtherPresentationsLeaveThemOut() throws {
        let fixture = Self.voiceoverFixture(root: URL(fileURLWithPath: "/Volumes/SHOOT-3/Shoot"))
        let none = try Self.buildVoiceovers(voiceovers: [])
        let old = try Handoff.make(shoot: fixture.shoot, root: URL(fileURLWithPath: "/Volumes/SHOOT-3/Shoot"), cut: fixture.cut,
                                   options: HandoffOptions(shootName: "Shoot", cutPresentation: .sections), words: { _ in nil },
                                   mediaStatus: { .available(URL(fileURLWithPath: "/Volumes/SHOOT-3/Shoot").appendingPathComponent($0.relativePath)) },
                                   generator: "cutgood-mac/1.0.0", generatedAt: Self.generatedAt)
        XCTAssertEqual(none, old)
        XCTAssertEqual(none.takes.map(\.name), ["01 Intro", "02 Gate", "04 Boarding"])
        XCTAssertEqual(none.takes.map(\.id), ["r5", "r6", "r7"])
        XCTAssertEqual(try Self.buildVoiceovers(presentation: .combinedProject), try Self.buildVoiceovers(voiceovers: [], presentation: .combinedProject))
        XCTAssertEqual(try Self.buildVoiceovers(presentation: .separateTakes), try Self.buildVoiceovers(voiceovers: [], presentation: .separateTakes))
    }

    func testVoiceoversOrderByNumberAndShareARecordingOnce() throws {
        var fixture = Self.voiceoverFixture(root: URL(fileURLWithPath: "/Volumes/SHOOT-3/Shoot")).voiceovers[0]
        var last = fixture
        last.id = "vo-9"; last.number = 9; last.title = "Outro"
        last.pieces = [.init(recordingId: "rec-2", startUs: 0, endUs: 1_000_000)]
        var first = fixture
        first.id = "vo-0"; first.number = 1; first.title = "Cold open"
        first.pieces = [.init(recordingId: "rec-1", startUs: 0, endUs: 500_000)]
        var empty = fixture
        empty.id = "vo-5"; empty.number = 5; empty.pieces = [.init(recordingId: "rec-1", startUs: 3_000_000, endUs: 3_000_000)]
        fixture.title = "  Why   this route "
        let handoff = try Self.buildVoiceovers(voiceovers: [last, fixture, empty, first])
        XCTAssertEqual(handoff.takes.map(\.name), ["01 Intro", "01 Cold open", "02 Gate", "03 Why this route", "04 Boarding", "09 Outro"],
                       "a voiceover goes before the first section numbered above it, the rest at the end; one with nothing kept is left out")
        XCTAssertEqual(handoff.assets.filter(\.isVoiceover).map(\.name), ["Recording 2.wav", "Recording 1.wav"], "each file once, in the order first used")
        XCTAssertThrowsError(try Self.buildVoiceovers(voiceovers: [{ var bad = fixture; bad.pieces[0].recordingId = "nope"; return bad }()]))
    }

    func testVoiceoverCutsFadeOutAndInAndAPieceThatGoesStraightOnDoesNot() throws {
        // The fixture: four pieces, every join a cut (a gap in a recording, or the next recording).
        let cut = try Self.buildVoiceovers().takes[2].sequence.spine
        XCTAssertEqual(HandoffPlanning.voiceoverFade, "1/200s", "5 ms: half the render's 10 ms crossfade")
        XCTAssertEqual(cut.map(\.fadeIn), [nil, "1/200s", "1/200s", "1/200s"], "never on the voiceover's first sound")
        XCTAssertEqual(cut.map(\.fadeOut), ["1/200s", "1/200s", "1/200s", nil], "nor its last")

        // Pieces that go straight on in their recording: no fade between them. Then a cut back.
        var voiceover = Self.voiceoverFixture(root: URL(fileURLWithPath: "/Volumes/SHOOT-3/Shoot")).voiceovers[0]
        voiceover.pieces = [.init(recordingId: "rec-1", startUs: 0, endUs: 2_000_000), .init(recordingId: "rec-1", startUs: 2_000_000, endUs: 4_000_000),
                            .init(recordingId: "rec-1", startUs: 4_500_000, endUs: 5_000_000), .init(recordingId: "rec-2", startUs: 0, endUs: 1_000_000)]
        let spine = try Self.buildVoiceovers(voiceovers: [voiceover]).takes[2].sequence.spine
        XCTAssertEqual(spine.map(\.fadeIn), [nil, nil, "1/200s", "1/200s"])
        XCTAssertEqual(spine.map(\.fadeOut), [nil, "1/200s", "1/200s", nil])

        // On-camera clips never fade; the fades survive the document's JSON.
        let handoff = try Self.buildVoiceovers()
        XCTAssertTrue(handoff.takes.filter { $0.segmentId != "vo-3" }.flatMap(\.sequence.spine).allSatisfy { $0.fadeIn == nil && $0.fadeOut == nil })
        XCTAssertEqual(try Handoff.decode(try handoff.encoded()), handoff)
        // A fade longer than its clip is refused.
        var bad = handoff
        bad.takes[2].sequence.spine[1].fadeIn = "10s"
        XCTAssertThrowsError(try bad.validate())
    }

    func testDuplicateTakeTitlesGetDistinctBrowserNames() throws {
        let shoot = Self.shoot()
        var cut = Self.cut(shoot)
        cut.segments[1].title = cut.segments[0].title
        let handoff = try Self.build(cut: .some(cut), options: HandoffOptions(shootName: "Flight 2026-09", cutPresentation: .separateTakes))
        XCTAssertEqual(handoff.takes.map(\.name), ["Pre-boarding", "Pre-boarding · 2"])
    }

    func testRewritingForAnotherRootChangesOnlySources() throws {
        let here = FCPXMLWriter.render(try Self.build())
        let there = FCPXMLWriter.render(try Self.build(root: URL(fileURLWithPath: "/Volumes/SHOOT-1 1/Flight 2026-09")))
        let a = here.components(separatedBy: "\n"), b = there.components(separatedBy: "\n")
        XCTAssertEqual(a.count, b.count)
        let changed = zip(a, b).filter { $0 != $1 }
        XCTAssertEqual(changed.count, 3)
        for (old, new) in changed {
            XCTAssertTrue(old.contains("<media-rep ") && new.contains("<media-rep "), old)
            XCTAssertEqual(old.replacingOccurrences(of: "SHOOT-1/", with: "SHOOT-1%201/"), new)
        }
    }

    func testExportNeverOverwritesAnEarlierExport() throws {
        let handoff = try Self.build()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("HandoffExport-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let first = try HandoffExport.write(handoff: handoff, to: directory, baseName: "Flight 2026-09 rough cut")
        XCTAssertEqual(first.bundle.lastPathComponent, "Flight 2026-09 rough cut.fcpxmld")
        XCTAssertEqual(first.flat.lastPathComponent, "Flight 2026-09 rough cut.fcpxml")
        let second = try HandoffExport.write(handoff: handoff, to: directory, baseName: "Flight 2026-09 rough cut")
        XCTAssertEqual(second.bundle.lastPathComponent, "Flight 2026-09 rough cut 2.fcpxmld")
        // Only the flat name taken still moves both on.
        try FileManager.default.removeItem(at: second.bundle)
        let third = try HandoffExport.write(handoff: handoff, to: directory, baseName: "Flight 2026-09 rough cut")
        XCTAssertEqual(third.flat.lastPathComponent, "Flight 2026-09 rough cut 3.fcpxml")
        XCTAssertEqual(try HandoffExport.write(handoff: handoff, to: directory, baseName: "../a/b: c").flat.lastPathComponent, "-a-b- c.fcpxml")
        XCTAssertEqual(try String(contentsOf: first.flat, encoding: .utf8), FCPXMLWriter.render(handoff))
    }
}
