import AVFoundation
import XCTest
@testable import FindGoodKit

final class VaultBundlesTests: XCTestCase {
    private var root: URL!
    private var card: URL { root.appendingPathComponent("card", isDirectory: true) }
    private var library: Library { Library(root: root.appendingPathComponent("library", isDirectory: true)) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func write(_ paths: [String]) throws {
        for path in paths {
            let url = card.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: url)
        }
    }

    private func check(_ bundle: CaptureBundle?, _ kind: CaptureBundle.Kind, _ names: [String], _ roles: [CaptureBundle.Member.Role],
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(bundle?.id, names[0], file: file, line: line)
        XCTAssertEqual(bundle?.kind, kind, file: file, line: line)
        XCTAssertEqual(bundle?.members.map(\.relativePath), names, file: file, line: line)
        XCTAssertEqual(bundle?.members.map(\.role), roles, file: file, line: line)
        XCTAssertEqual(bundle?.bytes, Int64(names.joined().utf8.count), file: file, line: line)
    }

    func testInsta360RecordingsAndOrphans() throws {
        let x3 = ["VID_20240113_205821_00_036.insv", "VID_20240113_205821_10_036.insv", "LRV_20240113_205821_11_036.lrv"]
        let x4 = ["VID_20250208_091223_00_001.INSV", "lrv_20250208_091223_01_001.LrV"]
        let x5 = "VID_20260525_221355_00_053.insv"
        let orphan = "LRV_20240109_080329_11_002.lrv"
        let photo = "IMG_20250213_170428_00_036.insp"
        let next = "VID_20240113_205821_00_037.insv"
        let other = "VID_20240113_205822_00_036.insv"
        let files = x3 + x4 + [x5, orphan, photo, next, other]
        try write(files.reversed())
        let bundles = try CaptureBundler.bundles(in: card)
        XCTAssertEqual(bundles.map(\.id), [x3[0], x4[0], x5, orphan, photo, next, other].sorted())
        XCTAssertEqual(bundles, try CaptureBundler.bundles(in: card))
        XCTAssertEqual(bundles.flatMap(\.members).map(\.relativePath).sorted(), files.sorted())
        let byID = Dictionary(uniqueKeysWithValues: bundles.map { ($0.id, $0) })
        check(byID[x3[0]], .insta360, x3, [.primary, .lens, .preview])
        check(byID[x4[0]], .insta360, x4, [.primary, .preview])
        check(byID[x5], .insta360, [x5], [.primary])
        check(byID[orphan], .insta360, [orphan], [.preview])
        check(byID[photo], .insta360, [photo], [.photo])
    }

    func testDJIPhoneAndXML() throws {
        let dji = ["DJI_0023.MP4", "DJI_0023.LRF", "DJI_0023.sRt", "DJI_0023.xml"]
        let phone = ["IMG_1234.MOV", "IMG_1234.AAE"]
        let still = ["IMG_1235.heic", "IMG_1235.aaE"]
        let xml = ["A.take.MXF", "A.take.XML", "A.takeM01.xML"]
        let singles = ["lonely.xml", "readme", "notes.aae", "film.LRF", "film.MP4", "VID_bad_00.insv"]
        let files = dji + phone + still + xml + singles
        try write(files + [".hidden/file.mov", "._IMG_1234.MOV"])
        let bundles = try CaptureBundler.bundles(in: card)
        XCTAssertEqual(bundles.flatMap(\.members).map(\.relativePath).sorted(), files.sorted())
        let byID = Dictionary(uniqueKeysWithValues: bundles.map { ($0.id, $0) })
        check(byID[dji[0]], .dji, dji, [.primary, .preview, .telemetry, .sidecar])
        check(byID[phone[0]], .iphone, phone, [.primary, .sidecar])
        check(byID[still[0]], .iphone, still, [.primary, .sidecar])
        check(byID[xml[0]], .withSidecar, xml, [.primary, .sidecar, .sidecar])
        for single in singles { check(byID[single], .single, [single], [.primary]) }
    }

    func testFoldersStaySeparate() throws {
        let first = "A/X3/VID_20250213_170428_00_036.insv"
        let second = "B/X3/LRV_20250213_170428_01_036.lrv"
        try write([first, second, "A/DJI_0023.MP4", "B/DJI_0023.LRF", "C/DJI_0023.XML", "A/IMG_1.MOV", "B/IMG_1.AAE"])
        let bundles = try CaptureBundler.bundles(in: card)
        XCTAssertEqual(bundles.count, 7)
        XCTAssertTrue(bundles.allSatisfy { $0.members.count == 1 })
        check(bundles.first { $0.id == first }, .insta360, [first], [.primary])
        check(bundles.first { $0.id == second }, .insta360, [second], [.preview])
    }
}
