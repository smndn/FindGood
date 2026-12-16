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

    func testCameraCompanionsAndMissingLens() throws {
        let rear = "VID_20240113_205821_10_036.insv"
        let preview = "LRV_20240113_205821_11_036.lrv"
        let live = ["IMG_1234.MOV", "IMG_1234.HEIC", "IMG_1234.AAE"]
        let telemetry = ["DJI_0023.mp4", "DJI_0023.SRT"]
        let sidecar = ["clip.mov", "clipM01.XML"]
        let all = [rear, preview] + live + telemetry + sidecar
        try write(all)
        let bundles = try CaptureBundler.bundles(in: card)
        let byID = Dictionary(uniqueKeysWithValues: bundles.map { ($0.id, $0) })
        check(byID[rear], .insta360, [rear, preview], [.primary, .preview])
        check(byID[live[0]], .iphone, live, [.primary, .photo, .sidecar])
        check(byID[telemetry[0]], .dji, telemetry, [.primary, .telemetry])
        check(byID[sidecar[0]], .withSidecar, sidecar, [.primary, .sidecar])
        XCTAssertEqual(bundles.flatMap(\.members).map(\.relativePath).sorted(), all.sorted())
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

    private let primary = "X3/VID_20240113_205821_00_036.insv"
    private let lens = "X3/VID_20240113_205821_10_036.insv"
    private let lrv = "X3/LRV_20240113_205821_11_036.LRV"

    func testScanKeepsOrdinaryVideosAndOnlyOneInstaClip() throws {
        let flat = ["A.MOV", "B.mp4", "C.M4v", "X3/VID_20240113_205821_00_036.MP4"]
        try write(flat + [primary, lens, lrv, "B.clean.mp4", ".hidden.mp4", "LRV_20250208_091223_01_001.lrv", "photo.insp"])
        let files = try SourceScan.scan(root: card)
        XCTAssertEqual(files.map(\.source.relativePath), (flat + [primary]).sorted())
        for file in files where flat.contains(file.source.relativePath) {
            XCTAssertNil(file.capture360)
            XCTAssertEqual(try Fingerprint.id(of: file.url, byteSize: file.source.byteSize),
                           try Fingerprint.id(of: card.appendingPathComponent(file.source.relativePath),
                                              byteSize: Int64(file.source.relativePath.utf8.count)))
        }
        let first = try XCTUnwrap(files.first)
        XCTAssertEqual(try Fingerprint.id(of: first.url, byteSize: first.source.byteSize), "fg1-b76c63ba3ed4638b7f93b12f")
        let raw = try XCTUnwrap(files.first { $0.capture360 != nil })
        XCTAssertEqual(raw.url.lastPathComponent, (primary as NSString).lastPathComponent)
        XCTAssertEqual(raw.source.byteSize, Int64(primary.utf8.count))
        XCTAssertEqual(raw.capture360?.bundle.members.map(\.relativePath), [primary, lens, lrv])
    }

    private func runFreePass() async throws -> ClipRecord {
        var options = Pipeline.Options()
        options.localOnly = true
        options.transcribe = false
        let finished = expectation(description: "Finished the clip")
        try await Pipeline(library: library, options: options).run(source: card) { event in
            switch event {
            case .failed(_, let reason, _, _): XCTFail(reason)
            case .finished: finished.fulfill()
            case .scanned(let files, _): XCTAssertEqual(files, 1)
            default: break
            }
        }
        await fulfillment(of: [finished], timeout: 1)
        let records = library.records()
        XCTAssertEqual(records.count, 1)
        return try XCTUnwrap(records.first)
    }

    func testSheetFactsAndPlaybackUseLRVButIDUsesPrimary() async throws {
        try write([primary, lens])
        try await movie(lrv)
        var record = try await runFreePass()
        let url = card.appendingPathComponent(primary)
        XCTAssertEqual(record.id, try Fingerprint.id(of: url, byteSize: Int64(primary.utf8.count)))
        XCTAssertEqual(record.source.relativePath, primary)
        XCTAssertTrue(record.is360)
        XCTAssertNil(record.problem)
        let capture = try XCTUnwrap(record.capture360)
        XCTAssertEqual(capture.analysisPath, lrv)
        XCTAssertEqual(record.filesToReveal(at: url).map(\.lastPathComponent), [primary, lens, lrv].map { ($0 as NSString).lastPathComponent })
        XCTAssertEqual(record.playbackURL(at: url)?.lastPathComponent, (lrv as NSString).lastPathComponent)
        let mirror = root.appendingPathComponent("mirror.insv")
        try FileManager.default.copyItem(at: url, to: mirror)
        XCTAssertEqual(record.filesToReveal(at: mirror), record.filesToReveal(at: url))
        XCTAssertEqual(record.playbackURL(at: mirror), record.playbackURL(at: url))
        let fromDisk = try FileIO.decoder.decode(ClipRecord.self, from: Data(contentsOf: library.recordURL(record.id)))
        XCTAssertEqual(fromDisk.capture360, capture)
        XCTAssertEqual(try XCTUnwrap(record.media).width, 160)
        XCTAssertNotNil(record.facts?.visual)
        XCTAssertNotNil(record.sheet)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.sheetURL(record.id).path))
        let again = try await runFreePass()
        XCTAssertEqual(again.capture360, capture)
        let media = try XCTUnwrap(record.media), sheet = try XCTUnwrap(record.sheet)
        XCTAssertTrue(Classifier.prompt(record: record, media: media, layout: sheet, brief: .aviation).contains("fisheye or equirectangular"))
        record.media?.durationSeconds = 360
        record.facts?.speech = Facts.Speech(share: 0.9, longestRunSeconds: 300, ranges: [], sounds: [])
        XCTAssertNil(PreScreen.reason(record))
        record.source.relativePath = "flat.mp4"
        record.facts?.capture360 = nil
        XCTAssertNotNil(PreScreen.reason(record))
        XCTAssertFalse(Classifier.prompt(record: record, media: media, layout: sheet, brief: .aviation).contains("fisheye or equirectangular"))
    }

    func testLensFallbackAndPreviewReplacement() async throws {
        try await movie(primary, width: 192)
        let first = try await runFreePass()
        XCTAssertEqual(first.capture360?.analysisPath, primary)
        XCTAssertEqual(first.media?.width, 192)
        XCTAssertNotNil(first.sheet)
        try write([lrv])
        let broken = try await runFreePass()
        XCTAssertEqual(broken.capture360?.analysisPath, primary)
        XCTAssertNotNil(broken.sheet)
        try FileManager.default.removeItem(at: card.appendingPathComponent(lrv))
        try await movie(lrv)
        let repaired = try await runFreePass()
        XCTAssertEqual(repaired.id, first.id)
        XCTAssertEqual(repaired.capture360?.analysisPath, lrv)
        XCTAssertEqual(repaired.media?.width, 160)
        XCTAssertNotNil(repaired.sheet)
    }

    func testNoPreviewStillFinishesAndIsSearchable() async throws {
        try write([primary, lens])
        let record = try await runFreePass()
        XCTAssertEqual(record.problem, "No preview yet")
        XCTAssertNil(record.sheet)
        XCTAssertNil(record.media)
        XCTAssertNil(record.classification)
        XCTAssertNil(record.capture360?.analysisPath)
        XCTAssertEqual(record.capture360?.bundle.members.map(\.relativePath), [primary, lens])
        let other = ClipRecord(id: "other", source: .init(root: card.path, relativePath: "flat.mp4", byteSize: 1, modified: Date()))
        let records = [record, other]
        let catalog = SearchCatalog(records: records, brief: .aviation)
        var query = SearchQuery()
        query.chosen["kind"] = ["360"]
        query.text = "360"
        let hits = ClipSearch.search(records, query, facets: catalog.facets, shots: false)
        XCTAssertEqual(hits.map(\.record.id), [record.id])
        let found = catalog.run(records, query, kind: .search, shots: true, order: .best, classifiedOnly: true)
        XCTAssertEqual(found.hits.map(\.record.id), [record.id])
        XCTAssertEqual(found.counts["kind"]?.first?.value, "360")
        let index = SearchIndex(library: library)
        try index.rebuild(from: records)
        let cli = try index.search("360")
        XCTAssertEqual(cli.map(\.id), [record.id])
        XCTAssertEqual(cli.first?.isClassified, false)
        XCTAssertEqual(cli.first?.description, "No preview yet")
        try await movie(lrv)
        let recovered = try await runFreePass()
        XCTAssertEqual(recovered.id, record.id)
        XCTAssertNotNil(recovered.sheet)
        XCTAssertNil(recovered.problem)
    }

    /// A small MP4 with a changing picture, saved under the camera's extension.
    private func movie(_ path: String, width: Int = 160) async throws {
        let url = card.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = root.appendingPathComponent("fixture.mp4")
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: 96
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: 96
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let pool = try XCTUnwrap(adaptor.pixelBufferPool)
        for frame in 0..<20 {
            while !input.isReadyForMoreMediaData && writer.status == .writing { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), Int32(40 + frame * 6), CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            XCTAssertTrue(adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, writer.error?.localizedDescription ?? "")
        try FileManager.default.moveItem(at: temp, to: url)
    }
}
