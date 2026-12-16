import XCTest
@testable import FindGoodKit
@testable import CutGoodShots
import CutGoodCore

/// The shot index on real footage, only when asked: `FINDGOOD_SHOT_CLIPS` lists video files (`|` between them,
/// `own:` before your own footage). Each is split into shots and framed, and a summary printed. With
/// `FINDGOOD_SHOT_AI=1` the first is also sorted and described by the Describing shots model, in a scratch library.
final class ShotFinderLiveTests: XCTestCase {
    func testRealClips() async throws {
        guard let list = ProcessInfo.processInfo.environment["FINDGOOD_SHOT_CLIPS"], !list.isEmpty else {
            throw XCTSkip("Set FINDGOOD_SHOT_CLIPS to run the shot index on real footage.")
        }
        let clips = list.split(separator: "|").map { item -> (URL, Bool) in
            item.hasPrefix("own:") ? (URL(fileURLWithPath: String(item.dropFirst(4))), true) : (URL(fileURLWithPath: String(item)), false)
        }
        for (url, own) in clips {
            let media = try await MediaProbe.probe(url)
            let began = Date()
            let result = try await ShotFinder.find(url: url, media: media, own: own)
            let index = result.index
            let seconds = Date().timeIntervalSince(began)
            let usable = index.shots.filter { !$0.codeUnusable }
            let cropped = index.shots.filter { $0.framing.crops }
            print(String(format: "SHOTS %@: %.0f s in %.0f s (%@), %d pieces, %d usable, %d cropped, %d bugs, captioned %.0f%%, active %.2f×%.2f",
                         url.lastPathComponent, media.durationSeconds, seconds, index.method, index.shots.count, usable.count, cropped.count,
                         index.picture.bugs.count, index.picture.captioned * 100, index.picture.active.w, index.picture.active.h))
            for bug in index.picture.bugs { print(String(format: "  bug at x %.2f y %.2f, %.2f × %.2f", bug.x, bug.y, bug.w, bug.h)) }
            for shot in index.shots.prefix(12) {
                print(String(format: "  %@ %.1f–%.1f %@ looks %.2f keeps %.0f%%", shot.id, shot.start, shot.end, shot.flags.joined(separator: ","),
                             shot.looks, (shot.framing.any?.keeps ?? 1) * 100))
            }
            XCTAssertFalse(index.shots.isEmpty)
            XCTAssertEqual(result.prints.count, index.shots.count)
            XCTAssertTrue(index.shots.allSatisfy { $0.end > $0.start && $0.start >= 0 && $0.end <= media.durationSeconds + 0.1 })
            if own { XCTAssertEqual(index.method, "take") }
        }

        // Painting a logo out, on a copy in a scratch library (never beside the footage itself).
        if ProcessInfo.processInfo.environment["FINDGOOD_SHOT_CLEAN"] == "1" {
            for (url, own) in clips where !own {
                let media = try await MediaProbe.probe(url)
                let found = try await ShotFinder.find(url: url, media: media, own: false)
                guard let marks = found.index.picture.marks, !marks.isEmpty else { continue }
                let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-clean-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                let copy = scratch.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.copyItem(at: url, to: copy)
                let began = Date()
                let out = try await ShotCleaner.clean(copy, marks: marks, width: media.width, height: media.height)
                let painted = try await MediaProbe.probe(out)
                print(String(format: "CLEAN %@: %d marks painted in %.0f s, %.0f s long, %@", url.lastPathComponent, marks.count,
                             Date().timeIntervalSince(began), painted.durationSeconds, out.path))
                XCTAssertEqual(painted.durationSeconds, media.durationSeconds, accuracy: 0.5)
                XCTAssertEqual(painted.width, media.width)
                if let keep = ProcessInfo.processInfo.environment["FINDGOOD_SHOT_CLEAN_KEEP"] {
                    try? FileManager.default.copyItem(at: out, to: URL(fileURLWithPath: keep).appendingPathComponent(out.lastPathComponent))
                }
                try? FileManager.default.removeItem(at: scratch)
            }
        }

        guard ProcessInfo.processInfo.environment["FINDGOOD_SHOT_AI"] == "1", let (url, own) = clips.first else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-shots-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        try library.label(own ? .broll : .overlay)
        let media = try await MediaProbe.probe(url)
        var record = ClipRecord(id: "live", source: .init(root: url.deletingLastPathComponent().path, relativePath: url.lastPathComponent,
                                                          byteSize: 1, modified: Date()))
        record.media = media
        if !own { var origin = ClipRecord.Origin(url: "https://example.com"); origin.title = url.deletingPathExtension().lastPathComponent; record.origin = origin }
        try library.save(record)
        guard let clients = await ShotIndexer.clients() else { throw XCTSkip("No signed-in CLI for the Describing shots model.") }
        let indexed = try await ShotIndexer(library: library).index(record, own: own, ai: clients.ai) { print("STEP \($0)") }
        let shots = indexed.shotIndex?.shots ?? []
        let uses = Dictionary(grouping: shots, by: { $0.use ?? "unsorted" }).mapValues(\.count)
        print("AI \(clients.ai.modelLabel): uses \(uses)")
        for shot in shots where shot.about != nil {
            print("  \(shot.id) \(String(format: "%.1f–%.1f", shot.start, shot.end)) \(shot.about!.view)/\(shot.about!.action): \(shot.about!.description)")
            print("     subjects: " + shot.about!.subjects.map { "\($0.name) (\($0.sure))" + ($0.new == true ? " NEW" : "") }.joined(separator: ", "))
        }
        XCTAssertTrue(shots.allSatisfy { $0.use != nil }, "every shot sorted")
        XCTAssertNotNil(indexed.shotIndex?.described)
        XCTAssertFalse(ShotDescriber.needsAI(indexed))
        // Search reads the described shots.
        XCTAssertEqual(ClipSearch.shots(indexed).count, shots.filter { $0.isBroll && $0.about != nil && $0.sameAs == nil && !$0.codeUnusable }.count)
    }
}
