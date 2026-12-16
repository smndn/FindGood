import XCTest
import CoreGraphics
import ImageIO
@testable import CutGoodCore

/// Simon's own pictures on the overlay timeline (docs/OWN_MEDIA.md, section 1): the chip's guess, where a
/// dropped file is kept, placing it, its sound in the preview and the Final Cut send, and the beat it joins.
final class OverlayOwnMediaTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-own-media-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    // MARK: The chip's guess

    func testTheChipGuessesByTheRules() {
        typealias P = OverlayOwnMedia.Probe
        XCTAssertEqual(OverlayOwnMedia.guess(P(isVideo: false, isGIF: true)), .meme, "a GIF")
        XCTAssertEqual(OverlayOwnMedia.guess(P(isVideo: true, seconds: 12, hasSound: true)), .meme, "a short video with sound")
        XCTAssertEqual(OverlayOwnMedia.guess(P(isVideo: true, seconds: 12, hasSound: false)), .overlay, "silent: found footage")
        XCTAssertEqual(OverlayOwnMedia.guess(P(isVideo: true, seconds: 75, hasSound: true)), .overlay, "a minute or more")
        XCTAssertEqual(OverlayOwnMedia.guess(P(isVideo: false, cameraPhoto: true)), .project, "a camera photo")
        XCTAssertEqual(OverlayOwnMedia.guess(P(isVideo: false)), .overlay, "any other picture")
    }

    // MARK: Where it is kept

    func testAFileKeptWithTheVideoResolvesInItsPackage() throws {
        let package = root.appendingPathComponent("Video.cutgoodvideo")
        let placed = PlacedClip(clipId: "project-1", libraryName: nil, libraryKind: "project", relativePath: "media/a.mov", title: "a", isStill: false,
                                sourceStart: 0, sourceDuration: 4, fit: nil)
        XCTAssertEqual(OverlayPlayback.resolver(libraries: [], package: package)(placed), package.appendingPathComponent("media/a.mov"))
        XCTAssertNil(OverlayPlayback.resolver(libraries: [])(placed), "no package: nowhere")
        var escape = placed
        escape.relativePath = "../../etc/passwd"
        XCTAssertNil(OverlayPlayback.resolver(libraries: [], package: package)(escape), "never outside the package")
    }

    // MARK: Placing it

    func testAnOldEditStillReads() throws {
        let json = #"""
        {"schemaVersion":"cutgood.overlay-edit.v1","segmentId":"s","clips":[{"id":"c1","beatId":"B001","lane":0,
         "start":{"wordId":"w1","offsetUs":0,"atUs":1000000},"end":{"wordId":"w2","offsetUs":0,"atUs":2600000},
         "source":{"found":{"_0":{"clipId":"fg1","libraryName":"Overlay","libraryKind":"overlay","relativePath":"a/b.mp4","title":"b","isStill":false}}},
         "sourceStart":2,"scale":0.85,"see":"b","animationStale":false}]}
        """#
        let edit = try VoiceoverStore.decoder().decode(OverlayEdit.self, from: Data(json.utf8))
        XCTAssertNil(edit.clips[0].sound)
        XCTAssertNil(edit.clips[0].foundSource?.shelf)
        XCTAssertNil(edit.clips[0].foundSource?.hasSound)
        XCTAssertFalse(edit.clips[0].playsSound, "found footage stays silent")
        // Written again without the new fields when they are nil.
        let text = String(decoding: try OverlayStore.encoder().encode(edit), as: UTF8.self)
        XCTAssertFalse(text.contains("\"sound\""))
        XCTAssertFalse(text.contains("\"shelf\""))
    }

    // MARK: The beat it belongs to

    // MARK: The Final Cut send

    // MARK: Helpers

    static func writeImage(to url: URL, type: String, camera: String? = nil) throws {
        let context = CGContext(data: nil, width: 8, height: 6, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        var props: [CFString: Any] = [:]
        if let camera { props[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFMake: camera, kCGImagePropertyTIFFModel: "iPhone"] }
        CGImageDestinationAddImage(destination, context.makeImage()!, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}
