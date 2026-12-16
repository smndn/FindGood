import XCTest
@testable import CutGoodCore

/// WP-04 acceptance: the shared goldens in `tests/conformance/handoff-v1/` serialize byte
/// for byte, and every rule in CUTTING_ROOM_PLAN.md §7.3 holds on every golden.
final class FCPXMLTests: XCTestCase {
    static let cases = ["single-clip", "two-cameras", "timecoded", "square-master", "vfr", "rough-cut-two-segments", "footage-keywords"]
    private static let timeAttributes: Set<String> = ["frameDuration", "start", "duration", "offset", "tcStart"]
    /// Children that may precede keywords and markers in a story element (FCPXML 1.11 DTD).
    private static let anchoredItems: Set<String> = ["asset-clip", "clip", "ref-clip", "sync-clip", "mc-clip", "title", "video", "audio", "gap", "spine", "audition"]

    static var goldenDirectory: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url.deleteLastPathComponent() }   // the CutGoodCore package
        return url.appendingPathComponent("Tests/Fixtures/conformance/handoff-v1")
    }
    static func golden(_ name: String) throws -> Handoff {
        try Handoff.decode(Data(contentsOf: goldenDirectory.appendingPathComponent("\(name).handoff.json")))
    }

    func testGoldensSerializeByteForByte() throws {
        for name in Self.cases {
            let expected = try? String(contentsOf: Self.goldenDirectory.appendingPathComponent("\(name).expected.fcpxml"), encoding: .utf8)
            let actual = FCPXMLWriter.render(try Self.golden(name))
            if actual != expected {
                let out = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).actual.fcpxml")
                try? actual.write(to: out, atomically: true, encoding: .utf8)
                XCTFail("\(name) differs from its golden; actual output written to \(out.path)")
            }
        }
    }

    func testDocumentHeaderAndTrailingNewline() throws {
        let xml = FCPXMLWriter.render(try Self.golden("single-clip"))
        XCTAssertTrue(xml.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE fcpxml>\n<fcpxml version=\"1.11\">\n"))
        XCTAssertTrue(xml.hasSuffix("</fcpxml>\n"))
        XCTAssertFalse(xml.contains("\r"))
    }

    func testSourceLivesOnMediaRepNeverOnAsset() throws {
        for name in Self.cases {
            let root = try parse(FCPXMLWriter.render(try Self.golden(name)))
            let assets = root.all("asset")
            XCTAssertFalse(assets.isEmpty)
            for asset in assets {
                XCTAssertNil(asset.attributes["src"], name)
                XCTAssertEqual(asset.children.map(\.name), ["media-rep"], name)
                let rep = asset.children[0]
                XCTAssertEqual(rep.attributes["kind"], "original-media")
                let src = try XCTUnwrap(rep.attributes["src"])
                XCTAssertTrue(src.hasPrefix("file:///"), src)
                XCTAssertNil(src.rangeOfCharacter(from: CharacterSet(charactersIn: " #&?<>\"")), src)
            }
        }
        let twoCameras = try parse(FCPXMLWriter.render(try Self.golden("two-cameras")))
        XCTAssertEqual(twoCameras.all("media-rep").last?.attributes["src"], "file:///Volumes/Flight%20SSD/B-Cam/C0042%20wide%20%26%20tail.MP4")
    }

    func testEveryTimeAttributeUsesRationalSyntax() throws {
        for name in Self.cases {
            let root = try parse(FCPXMLWriter.render(try Self.golden(name)))
            var count = 0
            for element in root.all() {
                for (key, value) in element.attributes where Self.timeAttributes.contains(key) {
                    XCTAssertTrue(value.range(of: "^(?:\\d+/\\d+s|0s)$", options: .regularExpression) != nil, "\(name) \(element.name) \(key)=\(value)")
                    count += 1
                }
            }
            XCTAssertGreaterThan(count, 5, name)
        }
    }

    func testSpineOffsetsAreContiguousAndOnTheSequenceGrid() throws {
        for name in Self.cases {
            let root = try parse(FCPXMLWriter.render(try Self.golden(name)))
            let frames = Dictionary(uniqueKeysWithValues: try root.all("format").map { ($0.attributes["id"]!, try time($0.attributes["frameDuration"])) })
            guard let sequence = root.all("sequence").first else { continue }
            let grid = try XCTUnwrap(frames[sequence.attributes["format"]!])
            var cursor = RationalTime.zero
            let clips = try XCTUnwrap(sequence.children.first { $0.name == "spine" }).children
            XCTAssertFalse(clips.isEmpty, name)
            for clip in clips {
                XCTAssertEqual(clip.name, "asset-clip")
                XCTAssertEqual(try time(clip.attributes["offset"]), cursor, "\(name) gap before \(clip.attributes["start"]!)")
                let duration = try time(clip.attributes["duration"])
                XCTAssertTrue(duration.isMultiple(of: grid), name)
                XCTAssertTrue(try time(clip.attributes["start"]).isMultiple(of: frames[clip.attributes["format"]!]!), name)
                cursor = try XCTUnwrap(cursor.adding(duration))
            }
        }
    }

    func testKeywordsStartAtTheirClipsAbsoluteStart() throws {
        for name in Self.cases {
            let root = try parse(FCPXMLWriter.render(try Self.golden(name)))
            for clip in root.all("asset-clip") {
                let start = try time(clip.attributes["start"]), end = try XCTUnwrap(start.adding(try time(clip.attributes["duration"])))
                let keywords = clip.children.filter { $0.name == "keyword" }
                for keyword in keywords {
                    let kStart = try time(keyword.attributes["start"])
                    XCTAssertGreaterThanOrEqual(kStart, start, "\(name) keyword before its clip")
                    XCTAssertLessThanOrEqual(try XCTUnwrap(kStart.adding(try time(keyword.attributes["duration"]))), end, name)
                }
                // Full-length keywords (camera, kind, a spine clip's segment) use the clip's
                // own start, never `0s` on a timecoded clip.
                if let first = keywords.first { XCTAssertEqual(first.attributes["start"], clip.attributes["start"], name) }
                for marker in clip.children where marker.name == "marker" {
                    let mStart = try time(marker.attributes["start"])
                    XCTAssertTrue(mStart >= start && mStart < end, "\(name) marker outside its clip")
                }
            }
        }
        let timecoded = try parse(FCPXMLWriter.render(try Self.golden("timecoded")))
        XCTAssertEqual(timecoded.all("asset").first?.attributes["start"], "2390490/30s")
        XCTAssertEqual(try time("2390490/30s"), RationalTime(num: 79_683, den: 1))
        XCTAssertEqual(timecoded.all("asset-clip").first?.children.first?.attributes["start"], "2390490/30s")
    }

    func testChildrenAreAnchoredThenKeywordsThenMarkers() throws {
        // DTD 1.10: `asset-clip (note?, …, anchored items, markers and keywords…)`, so a note comes first.
        func rank(_ name: String) -> Int { name == "note" ? -1 : Self.anchoredItems.contains(name) ? 0 : name == "keyword" ? 1 : name == "marker" ? 2 : 3 }
        for name in Self.cases {
            let root = try parse(FCPXMLWriter.render(try Self.golden(name)))
            for clip in root.all("asset-clip") {
                let ranks = clip.children.map { rank($0.name) }
                XCTAssertEqual(ranks, ranks.sorted(), "\(name): \(clip.children.map(\.name))")
                XCTAssertFalse(ranks.contains(3), name)
            }
        }
        // The helper orders children the same way when anchored items exist (overlays, later).
        var out = XMLText()
        out.open(0, "asset-clip", [("ref", "r1")])
        out.empty(1, "asset-clip", [("ref", "r2"), ("lane", "1")])
        FCPXMLWriter.clip(&out, 1, [("ref", "r3")], keywords: [HandoffKeyword(start: "0s", duration: "1/30s", value: "k")],
                          markers: [HandoffMarker(start: "0s", duration: "1/30s", value: "m")])
        out.close(0, "asset-clip")
        XCTAssertEqual(try parse(out.text).all("asset-clip")[2].children.map(\.name), ["keyword", "marker"])
    }

    /// A picture's move: each adjustment's keyframes in its `param` (a trim's inside `trim-rect`), in the DTD's order
    /// (crop, transform, blend); a picture that holds writes no `param`s, and its opacity as `adjust-blend`.
    func testAMoveWritesKeyframesInEachAdjustment() throws {
        let keys = [HandoffKeyframe(time: "15/30s", value: "0.85 0.85", interp: "ease", curve: "linear"),
                    HandoffKeyframe(time: "75/30s", value: "-0.82 0.82", interp: "ease", curve: "linear")]
        let moving = HandoffTransform(position: "1 2", trim: .init(left: "1", top: "0", right: "1", bottom: "0"), scaleXY: "0.85 0.85",
                                      rotation: "-10", opacity: "0",
                                      keyframes: HandoffKeyframes(scale: keys, trimLeft: [HandoffKeyframe(time: "15/30s", value: "1"), HandoffKeyframe(time: "75/30s", value: "5")],
                                                                  opacity: [HandoffKeyframe(time: "15/30s", value: "0"), HandoffKeyframe(time: "75/30s", value: "1")]))
        var out = XMLText()
        out.open(0, "video", [("ref", "r1")])
        FCPXMLWriter.adjustPicture(&out, 1, moving)
        out.close(0, "video")
        let root = try parse(out.text)
        XCTAssertEqual(root.all("video")[0].children.map(\.name), ["adjust-crop", "adjust-transform", "adjust-blend"])
        let transform = root.all("adjust-transform")[0]
        XCTAssertEqual(transform.attributes["scale"], "0.85 0.85")
        XCTAssertEqual(transform.attributes["rotation"], "-10")
        XCTAssertEqual(root.all("param").map { $0.attributes["name"] }, ["left", "scale", "amount"])
        XCTAssertEqual(root.all("keyframe").map { $0.attributes["time"] }, ["15/30s", "75/30s", "15/30s", "75/30s", "15/30s", "75/30s"])
        XCTAssertEqual(root.all("keyframe")[3].attributes["value"], "-0.82 0.82")
        XCTAssertEqual(root.all("keyframe")[3].attributes["interp"], "ease")
        XCTAssertEqual(root.all("trim-rect")[0].attributes["left"], "1")

        var plain = XMLText()
        FCPXMLWriter.adjustPicture(&plain, 0, HandoffTransform(scale: "0.5", opacity: "0.5"))
        XCTAssertEqual(plain.text, "<adjust-transform scale=\"0.5 0.5\"/>\n<adjust-blend amount=\"0.5\"/>\n")
        var before = XMLText()
        FCPXMLWriter.adjustPicture(&before, 0, HandoffTransform(position: "1 2", scale: "0.5"))
        XCTAssertEqual(before.text, "<adjust-transform position=\"1 2\" scale=\"0.5 0.5\"/>\n", "a picture that holds is written as before")
    }

    func testSquareMasterSequenceUsesAProjectedStandardFormat() throws {
        let root = try parse(FCPXMLWriter.render(try Self.golden("square-master")))
        let formats = Dictionary(uniqueKeysWithValues: root.all("format").map { ($0.attributes["id"]!, $0) })
        let sequenceFormat = try XCTUnwrap(formats[root.all("sequence")[0].attributes["format"]!])
        XCTAssertEqual(sequenceFormat.attributes["name"], "FFVideoFormat3840x2160p2997")
        XCTAssertEqual(sequenceFormat.attributes["frameDuration"], "1001/30000s")
        let assetFormat = try XCTUnwrap(formats[root.all("asset")[0].attributes["format"]!])
        XCTAssertEqual([assetFormat.attributes["width"], assetFormat.attributes["height"]], ["3840", "3840"])
        XCTAssertNil(assetFormat.attributes["name"])
        XCTAssertEqual(root.all("spine")[0].children[0].attributes["format"], root.all("asset")[0].attributes["format"])
    }

    func testAudioAttributesComeFromTheDocument() throws {
        let timecoded = try parse(FCPXMLWriter.render(try Self.golden("timecoded"))).all("asset")
        XCTAssertEqual(timecoded[1].attributes["audioRate"], "96k")
        let twoCameras = try parse(FCPXMLWriter.render(try Self.golden("two-cameras"))).all("asset")
        XCTAssertEqual(twoCameras[0].attributes["audioChannels"], "1")
        XCTAssertEqual(twoCameras[1].attributes["hasAudio"], "0")
        for key in ["audioSources", "audioChannels", "audioRate"] { XCTAssertNil(twoCameras[1].attributes[key]) }
        let vfr = try parse(FCPXMLWriter.render(try Self.golden("vfr")))
        XCTAssertEqual(vfr.all("asset")[0].attributes["audioRate"], "44.1k")
        XCTAssertTrue(vfr.all("project").isEmpty, "An event-only handoff has no project.")
        // A drop-frame camera keeps DF on its clips; the sequence stays NDF.
        let tc = try parse(FCPXMLWriter.render(try Self.golden("timecoded")))
        XCTAssertEqual(tc.all("asset-clip").map { $0.attributes["tcFormat"] }, ["NDF", "DF", "NDF", "DF"])
    }

    func testProjectOnlyLeavesOutEventClips() throws {
        var handoff = try Self.golden("two-cameras")
        handoff.options.projectOnly = true
        try handoff.validate()
        let root = try parse(FCPXMLWriter.render(handoff))
        let event = root.all("event")[0]
        XCTAssertEqual(event.children.map(\.name), ["project"])
        XCTAssertEqual(root.all("asset").count, 2)
        XCTAssertEqual(root.all("asset-clip").count, 3)
        try assertWellFormed(FCPXMLWriter.render(handoff), label: "project-only")
    }

    func testCompoundTakesHaveEditableSpinesAndBrowserReferences() throws {
        let handoff = try HandoffBuilderTests.build(options: HandoffOptions(shootName: "Flight 2026-09", cutPresentation: .separateTakes))
        let xml = FCPXMLWriter.render(handoff)
        let root = try parse(xml)
        XCTAssertEqual(root.all("media").count, 2)
        XCTAssertEqual(root.all("ref-clip").count, 2)
        XCTAssertTrue(root.all("project").isEmpty)
        let media = root.all("media")
        for (index, item) in media.enumerated() {
            let sequence = try XCTUnwrap(item.children.first)
            XCTAssertEqual(sequence.name, "sequence")
            XCTAssertEqual(sequence.children.first?.name, "spine")
            XCTAssertEqual(sequence.children.first?.children.count, handoff.takes[index].sequence.spine.count)
            XCTAssertEqual(root.all("ref-clip")[index].attributes["ref"], item.attributes["id"])
            XCTAssertNil(root.all("ref-clip")[index].attributes["format"], "FCPXML 1.11 does not permit format on ref-clip.")
        }
        try assertWellFormed(xml, label: "compound-takes")
    }

    func testVoiceoverCompoundSitsAtItsNumberWithOneAudioClipPerPiece() throws {
        let xml = FCPXMLWriter.render(try HandoffBuilderTests.buildVoiceovers())
        let root = try parse(xml)
        XCTAssertEqual(root.all("media").map { $0.attributes["name"] }, ["01 Intro", "02 Gate", "03 Why this route", "04 Boarding"])
        XCTAssertEqual(root.all("ref-clip").map { $0.attributes["name"] }, ["01 Intro", "02 Gate", "03 Why this route", "04 Boarding"])
        let voiceover = root.all("media")[2]
        let clips = voiceover.all("asset-clip")
        XCTAssertEqual(clips.count, 4)
        XCTAssertTrue(clips.allSatisfy { $0.attributes["format"] == nil }, "an audio-only clip has no format")
        XCTAssertEqual(root.all("ref-clip")[2].attributes["duration"], "59/5s", "354 frames at 30 fps")
        for asset in root.all("asset") where asset.attributes["hasVideo"] == "0" {
            XCTAssertNil(asset.attributes["format"])
            XCTAssertEqual(asset.attributes["hasAudio"], "1")
        }
        // Where each clip sits and how long it plays are whole frames.
        let frame = RationalTime(num: 1, den: 30)
        for clip in clips {
            XCTAssertTrue(try time(clip.attributes["offset"]).isMultiple(of: frame))
            XCTAssertTrue(try time(clip.attributes["duration"]).isMultiple(of: frame))
        }
        try assertWellFormed(xml, label: "sections-voiceover")
    }

    func testVoiceoverJoinsFadeOutAndInAsFinalCutWritesFadeHandles() throws {
        let xml = FCPXMLWriter.render(try HandoffBuilderTests.buildVoiceovers())
        let clips = try parse(xml).all("media")[2].all("asset-clip")
        func fades(_ clip: FCPXMLNode) -> [String] {
            guard let volume = clip.children.first(where: { $0.name == "adjust-volume" }) else { return [] }
            XCTAssertEqual(volume.children.map(\.name), ["param"])
            XCTAssertEqual(volume.children[0].attributes["name"], "amount")
            return volume.children[0].children.map { "\($0.name) \($0.attributes["duration"] ?? "")" }
        }
        XCTAssertEqual(clips.map(fades), [["fadeOut 1/200s"], ["fadeIn 1/200s", "fadeOut 1/200s"], ["fadeIn 1/200s", "fadeOut 1/200s"], ["fadeIn 1/200s"]])
        // Before the keyword, as the DTD orders an asset-clip's children.
        XCTAssertEqual(clips[1].children.map(\.name), ["adjust-volume"])
        // Written as Final Cut writes a clip's fade handles.
        let lines = xml.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
        XCTAssertTrue(lines.contains("""
            <asset-clip ref="r5" name="Recording 1.wav" offset="153/30s" start="357921/48000s" duration="62/30s" tcFormat="NDF" audioRole="dialogue.Voiceover">
            <adjust-volume>
            <param name="amount">
            <fadeIn duration="1/200s"/>
            <fadeOut duration="1/200s"/>
            </param>
            </adjust-volume>
            </asset-clip>
            """), xml)
        // No other clip anywhere has one.
        XCTAssertEqual(try parse(xml).all("adjust-volume").count, 4)
    }

    func testEscapesEveryAttribute() throws {
        var handoff = try Self.golden("single-clip")
        let nasty = "Tom's \"A&B\" <cam>\n\ttab\u{0001}é"
        handoff.options.eventName = nasty
        handoff.options.projectName = nasty
        handoff.assets[0].name = nasty
        handoff.assets[0].keywords[0].value = nasty
        handoff.assets[0].markers[0].value = nasty
        handoff.assets[0].markers[0].note = nasty
        try handoff.validate()
        let xml = FCPXMLWriter.render(handoff)
        XCTAssertTrue(xml.contains("name=\"Tom's &quot;A&amp;B&quot; &lt;cam&gt;&#10;&#9;tabé\""), xml)
        XCTAssertFalse(xml.contains("\u{0001}"))
        let root = try parse(xml)
        let clean = "Tom's \"A&B\" <cam>\n\ttabé"
        XCTAssertEqual(root.all("event")[0].attributes["name"], clean)
        XCTAssertEqual(root.all("marker")[0].attributes["note"], clean)
        XCTAssertEqual(root.all("keyword")[0].attributes["value"], clean)
        try assertWellFormed(xml, label: "escaping")
    }

    func testXmllintWellFormedness() throws {
        guard let xmllint = Self.xmllint else { throw XCTSkip("xmllint is not installed") }
        _ = xmllint
        for name in Self.cases { try assertWellFormed(FCPXMLWriter.render(try Self.golden(name)), label: name) }
    }

    /// `two-cameras` with its movies' sound turned off and their picture on (the mix as heard in apps/next): the first
    /// clip a stereo movie with a level, keyframe and fade in, and above it a mono movie with a level and a marker.
    static func soundOff() throws -> Handoff {
        var handoff = try golden("two-cameras")
        handoff.assets[0].audioChannels = 2
        var mono = handoff.assets[0]
        mono.id = "r9"; mono.name = "Mono"; mono.audioChannels = 1
        handoff.assets.append(mono)
        var sequence = try XCTUnwrap(handoff.sequence)
        var first = sequence.spine[0]
        first.volume = "-6dB"; first.volumeKeyframe = HandoffKeyframe(time: first.start, value: "-6dB"); first.fadeIn = "1/2s"
        first.audioOffChannels = 2
        var above = HandoffConnected(kind: .clip, ref: "r9", lane: 1, offset: first.start, name: "Mono", start: first.start, duration: "30030/30000s",
                                     formatId: first.formatId, audioRole: "dialogue")
        above.volume = "-3dB"; above.audioOffChannels = 1
        above.markers = [HandoffMarker(start: first.start, duration: "1001/30000s", value: "Look")]
        first.connected = [above]
        sequence.spine[0] = first
        handoff.sequence = sequence
        return handoff
    }

    /// A movie's sound turned off with its picture on: one `audio-channel-source` over all its file's channels
    /// (`"1, 2"`, `"1"` for mono), `enabled="0"`, after the markers as the DTD orders an `asset-clip`; its level,
    /// keyframe and fade still on the clip. A channel count its file doesn't have, or a clip with no sound, is refused.
    func testAMoviesSoundTurnedOffIsADisabledChannelSourceWithItsLevelKept() throws {
        let handoff = try Self.soundOff()
        XCTAssertNoThrow(try handoff.validate())
        let root = try parse(FCPXMLWriter.render(handoff))
        // The project's clips, not the event's browser clips of the same files.
        let sequence = try XCTUnwrap(root.all("sequence").first)
        let clips = sequence.all("asset-clip").filter { $0.attributes["ref"] == "r3" || $0.attributes["ref"] == "r9" }
        let stereo = try XCTUnwrap(clips.first { $0.attributes["ref"] == "r3" && $0.attributes["lane"] == nil })
        let mono = try XCTUnwrap(clips.first { $0.attributes["ref"] == "r9" })
        for (clip, channels) in [(stereo, "1, 2"), (mono, "1")] {
            let sources = clip.children.filter { $0.name == "audio-channel-source" }
            XCTAssertEqual(sources.map { $0.attributes }, [["srcCh": channels, "enabled": "0"]])
            XCTAssertNil(clip.attributes["enabled"], "the picture stays on")
            let names = clip.children.map(\.name)
            let at = try XCTUnwrap(names.firstIndex(of: "audio-channel-source"))
            XCTAssertTrue(names[..<at].allSatisfy { $0 != "filter-video" && $0 != "metadata" }, "\(names)")
            XCTAssertTrue(names[(at + 1)...].allSatisfy { ["filter-video", "filter-video-mask", "filter-audio", "metadata"].contains($0) }, "\(names)")
            XCTAssertTrue(names.contains("adjust-volume"), "its level kept")
        }
        XCTAssertEqual(stereo.children.map(\.name).suffix(3), ["keyword", "marker", "audio-channel-source"])
        XCTAssertEqual(mono.children.map(\.name), ["adjust-volume", "marker", "audio-channel-source"])
        let level = try XCTUnwrap(stereo.children.first { $0.name == "adjust-volume" })
        XCTAssertEqual(level.attributes["amount"], "-6dB")
        XCTAssertEqual(level.all("fadeIn").count, 1); XCTAssertEqual(level.all("keyframe").count, 1)
        XCTAssertEqual(try Handoff.decode(try handoff.encoded()), handoff, "survives the document's JSON")

        // Nothing written when it's on: the plain golden has none.
        XCTAssertFalse(FCPXMLWriter.render(try Self.golden("two-cameras")).contains("audio-channel-source"))
        var tooMany = handoff
        tooMany.sequence?.spine[0].audioOffChannels = 3
        XCTAssertThrowsError(try tooMany.validate(), "the file has two channels")
        var silent = handoff
        silent.sequence?.spine[1].audioOffChannels = 1
        XCTAssertThrowsError(try silent.validate(), "a clip with no sound")
    }

    /// Runs only where Final Cut's DTD is available (plan §9.2). libxml2 cannot resolve a
    /// DTD path containing spaces, so the DTD is copied to a temp directory first.
    func testFinalCutDTDValidation() throws {
        guard let dtdPath = ProcessInfo.processInfo.environment["CUTGOOD_FCPXML_DTD"], !dtdPath.isEmpty else {
            throw XCTSkip("Set CUTGOOD_FCPXML_DTD to Final Cut's FCPXMLv1_11.dtd to validate against it.")
        }
        guard let xmllint = Self.xmllint else { throw XCTSkip("xmllint is not installed") }
        let directory = try temporaryDirectory()
        let dtd = directory.appendingPathComponent("FCPXMLv1_11.dtd")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: dtdPath), to: dtd)
        var documents = try Self.cases.map { ($0, try Self.golden($0)) }
        var projectOnly = try Self.golden("two-cameras")
        projectOnly.options.projectOnly = true
        documents.append(("project-only", projectOnly))
        documents.append(("compound-takes", try HandoffBuilderTests.build(options: HandoffOptions(shootName: "Flight 2026-09", cutPresentation: .separateTakes))))
        documents.append(("sound-off", try Self.soundOff()))
        // Every picture HDR: each clip conformed (`adjust-colorConform`, last of the video adjustments).
        documents += documents.map { ("\($0.0)-hdr", $0.1.conformingHDR { _ in .hlg }) }
        for (name, handoff) in documents {
            let file = directory.appendingPathComponent("\(name).fcpxml")
            try FCPXMLWriter.render(handoff).write(to: file, atomically: true, encoding: .utf8)
            let (status, output) = try run(xmllint, ["--noout", "--dtdvalid", dtd.path, file.path])
            XCTAssertEqual(status, 0, "\(name) fails Final Cut's DTD: \(output)")
        }
    }

    /// The presentation the Cutting Room and Assemble export by default: one compound per
    /// section, its parts in order, alternative takes beside it. Checked on the rough cut's
    /// segments and on a Sections cut with several parts, alternatives and a second camera.
    func testFinalCutDTDValidationOfSections() throws {
        guard let dtdPath = ProcessInfo.processInfo.environment["CUTGOOD_FCPXML_DTD"], !dtdPath.isEmpty else {
            throw XCTSkip("Set CUTGOOD_FCPXML_DTD to Final Cut's FCPXMLv1_11.dtd to validate against it.")
        }
        guard let xmllint = Self.xmllint else { throw XCTSkip("xmllint is not installed") }
        let directory = try temporaryDirectory()
        let dtd = directory.appendingPathComponent("FCPXMLv1_11.dtd")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: dtdPath), to: dtd)
        let shoot = HandoffBuilderTests.shoot()
        func take(_ id: String, _ section: String, _ part: String, _ clip: String, _ range: (Double, Double), preferred: Bool = false) -> CutSegment {
            let source = shoot.clip(clip)!.source!
            let placement = CutSegmentClip(id: "\(id)-p", clipId: clip, edit: EditDocument(ranges: [
                SourceRange(id: "\(id)-r", assetId: source.id, sourceSha256: source.fingerprint, sourceDurationUs: source.durationUs,
                            startUs: Int64(range.0 * 1_000_000), endUs: Int64(range.1 * 1_000_000))
            ]))
            return CutSegment(id: id, title: "\(part) · \(id)", clips: [placement], takeGroupID: "section-\(section.filter(\.isLetter)):\(part)",
                              sceneTitle: section, isPreferredTake: preferred)
        }
        let sectionsCut = CutAssembly(id: "sections", name: "Sections", segments: [
            take("w1", "01 Intro", "welcome", "a1", (1, 3)), take("w2", "01 Intro", "welcome", "a1", (4, 6), preferred: true),
            take("p1", "01 Intro", "prices", "a2", (2, 5)),
            take("r1", "02 The wing & the view", "wing", "b1", (1, 4)),
            take("g1", "03 Gate", "gate", "a1", (12, 14)), take("g2", "03 Gate", "gate", "a3", (1, 3)),
        ])
        let sections = HandoffOptions(shootName: "Flight 2026-09", cutPresentation: .sections)
        var projectOnly = sections
        projectOnly.projectOnly = true
        let documents: [(String, Handoff)] = [
            ("sections-rough-cut", try HandoffBuilderTests.build(options: sections)),
            ("sections", try HandoffBuilderTests.build(cut: .some(sectionsCut), options: sections)),
            ("sections-project-only", try HandoffBuilderTests.build(cut: .some(sectionsCut), options: projectOnly)),
            ("sections-voiceover", try HandoffBuilderTests.buildVoiceovers()),
        ]
        for (name, handoff) in documents {
            XCTAssertFalse(handoff.takes.isEmpty, "\(name) has sections")
            let file = directory.appendingPathComponent("\(name).fcpxml")
            try FCPXMLWriter.render(handoff).write(to: file, atomically: true, encoding: .utf8)
            let (status, output) = try run(xmllint, ["--noout", "--dtdvalid", dtd.path, file.path])
            XCTAssertEqual(status, 0, "\(name) fails Final Cut's DTD: \(output)")
        }
    }

    /// The overlay export (`PlacementFCPXML`): today's placeholders, and made beats as clips (trimmed,
    /// short, at another rate than the sequence, beside found footage and a still).
    func testFinalCutDTDValidationOfPlacementWithMadeClips() throws {
        guard let dtdPath = ProcessInfo.processInfo.environment["CUTGOOD_FCPXML_DTD"], !dtdPath.isEmpty else {
            throw XCTSkip("Set CUTGOOD_FCPXML_DTD to Final Cut's FCPXMLv1_11.dtd to validate against it.")
        }
        guard let xmllint = Self.xmllint else { throw XCTSkip("xmllint is not installed") }
        let directory = try temporaryDirectory()
        let dtd = directory.appendingPathComponent("FCPXMLv1_11.dtd")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: dtdPath), to: dtd)
        func file(_ name: String, rate: Int64, frames: Int64) -> PlacementFCPXML.MadeMedia {
            PlacementFCPXML.MadeMedia(url: URL(fileURLWithPath: "/Users/me/Animations/\(name)"), width: 1920, height: 1080, rate: RationalRate(num: rate, den: 1),
                                      frames: frames, hasAlpha: true, format: "hevc-alpha", name: "\(name) & v2")
        }
        let slots = [PlacementTests.made("B001", 1, 12, label: "Exact"), PlacementTests.made("B002", 12, 18, .graphic, label: "Trimmed <longer>"),
                     PlacementTests.made("B003", 20, 34, label: "Short"), PlacementTests.made("B004", 35, 38, .map, label: "Placeholder")]
        let files = ["B001": file("a.mp4", rate: 30, frames: 330), "B002": file("b.mov", rate: 25, frames: 275), "B003": file("a.mp4", rate: 30, frames: 330)]
        func made(_ rate: Int64) -> String {
            PlacementFCPXML.render(projectName: "P & Q", eventName: "E", rate: RationalRate(num: rate, den: 1), voiceover: PlacementTests.voiceover(seconds: 40), slots: slots,
                                   resolve: { _ in nil }, probe: { _ in nil }, made: { files[$0.id] }, exists: { _ in true }).xml
        }
        let madeFile = file("m.mp4", rate: 30, frames: 20)
        let documents = [("placeholders", PlacementTests.harbour().xml), ("made-30", made(30)), ("made-25", made(25)),
                         ("made-with-found", PlacementTests.harbour(made: { _ in madeFile }, exists: { _ in true }).xml)]
        for (name, xml) in documents {
            let path = directory.appendingPathComponent("\(name).fcpxml")
            try xml.write(to: path, atomically: true, encoding: .utf8)
            let (status, output) = try run(xmllint, ["--noout", "--dtdvalid", dtd.path, path.path])
            XCTAssertEqual(status, 0, "\(name) fails Final Cut's DTD: \(output)")
        }
    }

    func testWriteProducesBundleAndFlatTwin() throws {
        let handoff = try Self.golden("two-cameras")
        let directory = try temporaryDirectory()
        let bundle = directory.appendingPathComponent("Airport day.fcpxmld"), flat = directory.appendingPathComponent("Airport day.fcpxml")
        try FCPXMLWriter.write(handoff, bundleURL: bundle, flatURL: flat)
        let info = try Data(contentsOf: bundle.appendingPathComponent("Info.fcpxml"))
        XCTAssertEqual(String(decoding: info, as: UTF8.self), FCPXMLWriter.render(handoff))
        XCTAssertEqual(try Data(contentsOf: flat), info)
        XCTAssertEqual(try Handoff.decode(Data(contentsOf: bundle.appendingPathComponent("handoff.json"))), handoff)

        // Rewriting replaces the whole bundle and leaves no staging directories behind.
        var second = try Self.golden("single-clip")
        second.options.projectOnly = true
        try "stale".write(to: bundle.appendingPathComponent("stale.txt"), atomically: true, encoding: .utf8)
        try FCPXMLWriter.write(second, bundleURL: bundle, flatURL: flat)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: bundle.path).sorted(), ["Info.fcpxml", "handoff.json"])
        XCTAssertEqual(try String(contentsOf: flat, encoding: .utf8), FCPXMLWriter.render(second))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), ["Airport day.fcpxml", "Airport day.fcpxmld"])

        // An invalid document writes nothing.
        var broken = handoff
        broken.sequence?.spine[1].offset = "0s"
        let other = directory.appendingPathComponent("Broken.fcpxmld")
        XCTAssertThrowsError(try FCPXMLWriter.write(broken, bundleURL: other))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
    }

    // MARK: Helpers

    static var xmllint: String? {
        ["/usr/bin/xmllint", "/opt/homebrew/bin/xmllint", "/usr/local/bin/xmllint"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func assertWellFormed(_ xml: String, label: String) throws {
        guard let xmllint = Self.xmllint else { return }
        let file = try temporaryDirectory().appendingPathComponent("\(label).fcpxml")
        try xml.write(to: file, atomically: true, encoding: .utf8)
        let (status, output) = try run(xmllint, ["--noout", file.path])
        XCTAssertEqual(status, 0, "\(label) is not well-formed: \(output)")
    }

    private func run(_ executable: String, _ arguments: [String]) throws -> (Int32, String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe; process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("FCPXMLTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func time(_ text: String?) throws -> RationalTime {
        try XCTUnwrap(text.flatMap { RationalTime(fcpxml: $0) }, "Not an FCPXML time: \(text ?? "nil")")
    }

    private func parse(_ xml: String) throws -> FCPXMLNode {
        try XCTUnwrap(FCPXMLNode.parse(xml), "Could not parse the writer's output.")
    }
}

/// A minimal element tree for assertions. Foundation's `XMLParser` needs FoundationXML,
/// which the Linux harness cannot load, so this reads the writer's regular output
/// directly; `xmllint` is what proves well-formedness.
final class FCPXMLNode {
    let name: String
    let attributes: [String: String]
    var children: [FCPXMLNode] = []
    init(name: String, attributes: [String: String]) { self.name = name; self.attributes = attributes }
    /// Every element in document order, optionally only those called `name`.
    func all(_ name: String? = nil) -> [FCPXMLNode] {
        var result: [FCPXMLNode] = []
        func walk(_ node: FCPXMLNode) {
            if name == nil || node.name == name { result.append(node) }
            node.children.forEach(walk)
        }
        walk(self)
        return result
    }

    /// Elements and attributes only; the writer emits no text nodes, comments or CDATA.
    static func parse(_ xml: String) -> FCPXMLNode? {
        let tag = try! NSRegularExpression(pattern: "<(/?)([A-Za-z][A-Za-z0-9-]*)((?:\\s+[A-Za-z][A-Za-z0-9:-]*=\"[^\"<]*\")*)\\s*(/?)>")
        let attribute = try! NSRegularExpression(pattern: "([A-Za-z][A-Za-z0-9:-]*)=\"([^\"]*)\"")
        let text = xml as NSString
        var root: FCPXMLNode?, stack: [FCPXMLNode] = []
        for match in tag.matches(in: xml, range: NSRange(location: 0, length: text.length)) {
            let closing = text.substring(with: match.range(at: 1)) == "/", name = text.substring(with: match.range(at: 2))
            if closing {
                guard stack.last?.name == name else { return nil }
                stack.removeLast(); continue
            }
            let list = text.substring(with: match.range(at: 3))
            var attributes: [String: String] = [:]
            for a in attribute.matches(in: list, range: NSRange(location: 0, length: (list as NSString).length)) {
                attributes[(list as NSString).substring(with: a.range(at: 1))] = unescape((list as NSString).substring(with: a.range(at: 2)))
            }
            let node = FCPXMLNode(name: name, attributes: attributes)
            if let parent = stack.last { parent.children.append(node) } else if root == nil { root = node } else { return nil }
            if text.substring(with: match.range(at: 4)) != "/" { stack.append(node) }
        }
        return stack.isEmpty ? root : nil
    }

    static func unescape(_ value: String) -> String {
        var out = "", rest = Substring(value)
        while let amp = rest.firstIndex(of: "&"), let semi = rest[amp...].firstIndex(of: ";") {
            out += rest[..<amp]
            let entity = rest[rest.index(after: amp)..<semi]
            switch entity {
            case "amp": out += "&"
            case "lt": out += "<"
            case "gt": out += ">"
            case "quot": out += "\""
            case "apos": out += "'"
            default:
                let code = entity.hasPrefix("#x") ? UInt32(entity.dropFirst(2), radix: 16) : entity.hasPrefix("#") ? UInt32(entity.dropFirst()) : nil
                if let code, let scalar = Unicode.Scalar(code) { out.unicodeScalars.append(scalar) } else { out += rest[amp...semi] }
            }
            rest = rest[rest.index(after: semi)...]
        }
        return out + rest
    }
}
