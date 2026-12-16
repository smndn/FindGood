import XCTest
@testable import CutGoodDownloads

final class StandaloneStateTests: XCTestCase {
    func testMigrationMergesLaterRestsOnceAndBothAppsObserveNewRests() async throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: support) }
        let old = support.appendingPathComponent("org.cutgood.findgood/rests.json")
        let neutral = support.appendingPathComponent("CutGood/downloads/rests.json")
        let until = Date().addingTimeInterval(3600)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        for file in [old, neutral] { try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true) }
        try encoder.encode(["youtube.com": HostGate.Saved(until: until, strikes: 2)]).write(to: old)
        try encoder.encode(["youtube.com": HostGate.Saved(until: until.addingTimeInterval(100), strikes: 3)]).write(to: neutral)
        XCTAssertEqual(SharedDownloadState.restsFile(support: support), neutral)
        XCTAssertEqual(HostGate.read(neutral)["youtube.com"]?.strikes, 3)
        try encoder.encode(["youtube.com": HostGate.Saved(until: until.addingTimeInterval(10000), strikes: 9)]).write(to: old)
        _ = SharedDownloadState.restsFile(support: support)
        XCTAssertEqual(HostGate.read(neutral)["youtube.com"]?.strikes, 3, "Import must not run again")
        let next = HostGate(saving: neutral), findgood = HostGate(saving: neutral)
        await next.leave("youtube.com via phone", blocked: true)
        let observed = await findgood.restingUntil("youtube.com via phone")
        XCTAssertNotNil(observed)
    }

    func testNextKeepsOrdinaryRestsLocallyWhileYouTubeIsSharedBothWays() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shared = folder.appendingPathComponent("shared/rests.json"), local = folder.appendingPathComponent("next/rests.json")
        let next = HostGate(saving: local, sharingYouTube: shared), findgood = HostGate(saving: shared)
        await next.leave("vimeo.com", blocked: true)
        await next.leave("youtube.com", blocked: true)
        let foreignVimeo = await findgood.restingUntil("vimeo.com"), youtube = await findgood.restingUntil("youtube.com")
        XCTAssertNil(foreignVimeo); XCTAssertNotNil(youtube)
        XCTAssertNotNil(HostGate.read(local)["vimeo.com"])
        await findgood.leave("youtube.com via phone", blocked: true)
        let phone = await next.restingUntil("youtube.com via phone")
        XCTAssertNotNil(phone)
        await findgood.leave("example.com", blocked: true)
        await next.leave("youtube.com via next", blocked: true)
        XCTAssertNotNil(HostGate.read(shared)["example.com"], "A Next save must preserve unrelated FindGood state")
        let foreignSite = await next.restingUntil("example.com")
        XCTAssertNil(foreignSite)
    }

    func testToolsPreferHomebrewThenNextAndOnlyThenLegacyAndRequireExecutable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let choices = (0..<4).map { root.appendingPathComponent("tool-\($0)") }
        for url in choices { try Data().write(to: url); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        XCTAssertEqual(DownloadTools.find("yt-dlp", candidates: choices), choices[0])
        try FileManager.default.removeItem(at: choices[0]); try FileManager.default.removeItem(at: choices[1])
        XCTAssertEqual(DownloadTools.find("yt-dlp", candidates: choices), choices[2])
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: choices[2].path)
        XCTAssertEqual(DownloadTools.find("yt-dlp", candidates: choices), choices[3])
        let paths = DownloadTools.candidates("ffmpeg", home: root).map(\.path)
        XCTAssertTrue(paths[0].hasPrefix("/opt/homebrew/")); XCTAssertTrue(paths[2].contains("CutGood Next/bin")); XCTAssertTrue(paths[3].contains("org.cutgood.findgood/bin"))
        XCTAssertTrue(YouTubePermit.folder.path.hasSuffix("CutGood/downloads"))
    }
}
