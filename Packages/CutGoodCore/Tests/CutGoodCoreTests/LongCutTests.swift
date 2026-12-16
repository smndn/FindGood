import XCTest
import AVFoundation
@testable import CutGoodCore

/// A full-length video's cut: thousands of kept ranges across a dozen sections. The cut's own
/// range cap (`CutAssembly.rangeLimit`) is apart from the edit contract's 500, which a single
/// take's edit keeps; the cut validates, saves, plays, and hands off to Final Cut at that size.
final class LongCutTests: XCTestCase {
    private static let hash = String(repeating: "a", count: 64)
    private static let transcriptHash = String(repeating: "b", count: 64)
    private static let clipCount = 8
    /// Half an hour each, as a long talking recording.
    private static let clipUs: Int64 = 30 * 60 * 1_000_000

    private static func source(_ index: Int) -> ReferencedSource {
        ReferencedSource(id: "src-c\(index)", relativePath: "A-Cam/C\(index).mov", byteSize: 1_000_000, fingerprint: hash, durationUs: clipUs,
                         frameRate: RationalRate(num: 30, den: 1), isVariableFrameRate: false, width: 1920, height: 1080,
                         audio: AudioLayout(sampleRateHz: 48_000, channels: 2, startUs: 0, durationUs: clipUs),
                         probedAt: Date(timeIntervalSince1970: 1_789_000_000))
    }
    static func shoot() -> Shoot {
        Shoot(name: "Qantas Economy Plus", root: ShootRoot(rootPathHint: "/Volumes/SHOOT/Qantas"),
              cameras: [CameraGroup(id: "a", name: "A-Cam", relativePath: "A-Cam", sortOrder: 0)],
              clips: (0..<clipCount).map { index in
                  ShootClip(id: "c\(index)", cameraId: "a", relativePath: "A-Cam/C\(index).mov", filename: "C\(index).mov", byteSize: 1_000_000,
                            modifiedAt: Date(timeIntervalSince1970: 1_789_000_000 + Double(index) * 3_600), source: source(index))
              }, thresholdsVersion: "t1")
    }

    /// A Sections cut of `total` ranges as a tight transcript cut makes them: twelve sections, each
    /// of parts one placement long (a retake beside every third part), 0.4 s kept every 0.6 s.
    static func sectionsCut(ranges total: Int, perPlacement: Int = 40, sections: Int = 12) -> CutAssembly {
        var segments: [CutSegment] = [], made = 0, placement = 0
        let placements = (total + perPlacement - 1) / perPlacement
        for p in 0..<placements {
            let count = min(perPlacement, total - made)
            let clip = placement % clipCount, section = p * sections / placements
            let offset = Int64(placement / clipCount) * Int64(perPlacement) * 600_000 % (clipUs - Int64(perPlacement) * 600_000)
            let ranges = (0..<count).map { i -> SourceRange in
                let start = offset + Int64(i) * 600_000
                return SourceRange(id: "r\(i)", assetId: "src-c\(clip)", sourceSha256: hash, sourceDurationUs: clipUs, startUs: start, endUs: start + 400_000,
                                   transcriptId: "transcript-c\(clip)", transcriptSha256: transcriptHash)
            }
            let edit = CutSegmentClip(id: "p\(p)", clipId: "c\(clip)", edit: EditDocument(ranges: ranges),
                                      transcriptPin: CutTranscriptPin(transcriptId: "transcript-c\(clip)", transcriptSha256: transcriptHash),
                                      note: "Tightened: −12 s")
            let part = p % 3 == 2 ? p - 1 : p
            segments.append(CutSegment(id: "s\(p)", title: "Part \(part) · Take \(p == part ? 1 : 2)", ordering: .manual, clips: [edit],
                                       takeGroupID: "section-sec\(section):part\(part)", sceneTitle: String(format: "%02d Section %d", section + 1, section + 1),
                                       takeNumber: p == part ? 1 : 2))
            made += count; placement += 1
        }
        return CutAssembly(id: "sections", name: "Sections", segments: segments)
    }

    private static func mediaStatus(_ clip: ShootClip) -> ClipMediaStatus { .available(URL(fileURLWithPath: "/Volumes/SHOOT/Qantas").appendingPathComponent(clip.relativePath)) }

    // MARK: The two caps

    func testTheCloudEditKeepsItsFiveHundredRangeCap() throws {
        let ranges = (0..<501).map { i in SourceRange(id: "r\(i)", assetId: "src", sourceSha256: Self.hash, sourceDurationUs: 10_000_000,
                                                      startUs: Int64(i) * 10_000, endUs: Int64(i) * 10_000 + 5_000) }
        XCTAssertThrowsError(try EditDocument(ranges: ranges).validate())
        XCTAssertNoThrow(try EditDocument(ranges: Array(ranges.prefix(500))).validate())
        XCTAssertEqual(EditDocument.contractRangeLimit, 500)
        // Raised for a cut's combined document, it still refuses to be written as an edit, and no
        // edit document reads with more than 500.
        let combined = EditDocument(ranges: ranges, rangeLimit: CutAssembly.rangeLimit)
        XCTAssertNoThrow(try combined.validate())
        XCTAssertThrowsError(try JSONEncoder().encode(combined))
        let json = try JSONEncoder().encode(EditDocument(ranges: Array(ranges.prefix(500))))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        object["ranges"] = (object["ranges"] as? [Any] ?? []) + [try JSONSerialization.jsonObject(with: JSONEncoder().encode(ranges[500]))]
        XCTAssertThrowsError(try JSONDecoder().decode(EditDocument.self, from: JSONSerialization.data(withJSONObject: object)))
        // Every other check holds at the cut's cap.
        var duplicate = ranges; duplicate[1].id = "r0"
        XCTAssertThrowsError(try EditDocument(ranges: duplicate, rangeLimit: CutAssembly.rangeLimit).validate())
        var backwards = ranges; backwards[3].endUs = backwards[3].startUs
        XCTAssertThrowsError(try EditDocument(ranges: backwards, rangeLimit: CutAssembly.rangeLimit).validate())
        XCTAssertEqual(combined, EditDocument(ranges: ranges), "the cap is not part of the edit")
    }

    // MARK: Assembly and planning

    // MARK: Final Cut

    func testALongCutHandsOffAsSectionsAndPassesFinalCutsDTD() throws {
        let cut = Self.sectionsCut(ranges: 5_000)
        let handoff = try Handoff.make(shoot: Self.shoot(), root: URL(fileURLWithPath: "/Volumes/SHOOT/Qantas"), cut: cut,
                                       options: HandoffOptions(shootName: "Qantas Economy Plus", cutPresentation: .sections),
                                       words: { _ in nil }, mediaStatus: Self.mediaStatus, generator: "cutgood-mac/1.0.0",
                                       generatedAt: Date(timeIntervalSince1970: 1_790_000_000))
        let spine = handoff.takes.flatMap(\.sequence.spine)
        XCTAssertEqual(Set(handoff.takes.map(\.name)).count, handoff.takes.count)
        XCTAssertGreaterThanOrEqual(spine.count, 1_000)
        let xml = FCPXMLWriter.render(handoff)
        print("LONGCUT fcpxml 5000 ranges: \(xml.utf8.count) bytes, \(handoff.takes.count) takes, \(spine.count) spine clips")
        guard let dtdPath = ProcessInfo.processInfo.environment["CUTGOOD_FCPXML_DTD"], !dtdPath.isEmpty else {
            throw XCTSkip("Set CUTGOOD_FCPXML_DTD to Final Cut's FCPXMLv1_11.dtd to validate against it.")
        }
        guard let xmllint = FCPXMLTests.xmllint else { throw XCTSkip("xmllint is not installed") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LongCutTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        // Copied beside the file, as FCPXMLTests does: xmllint does not resolve a path with spaces.
        let dtd = directory.appendingPathComponent("FCPXMLv1_11.dtd")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: dtdPath), to: dtd)
        let file = directory.appendingPathComponent("long-sections.fcpxml")
        try xml.write(to: file, atomically: true, encoding: .utf8)
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: xmllint)
        process.arguments = ["--noout", "--dtdvalid", dtd.path, file.path]
        process.standardOutput = pipe; process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "A long Sections cut fails Final Cut's DTD: \(output.prefix(2_000))")
    }

    // MARK: Time
}
