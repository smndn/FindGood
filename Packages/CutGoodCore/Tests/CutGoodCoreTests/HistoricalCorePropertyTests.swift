import XCTest
@testable import CutGoodCore

private let rates = [
    RationalRate(num: 24_000, den: 1_001), RationalRate(num: 25, den: 1),
    RationalRate(num: 30_000, den: 1_001), RationalRate(num: 60_000, den: 1_001),
]

final class HistoricalCorePropertyTests: XCTestCase {
    func testRationalFrameGridNeverRoundsAcrossAnEditBoundary() {
        let gen = Gen { r in [r.int(0...3), r.int(0...3), r.int(1...200_000), r.int(-2...2)] }
        forAll(seed: 3101, gen, shrink: { values in
            Shrink.array(values, elements: { Shrink.int($0) }).filter { $0.count == 4 && $0[2] > 0 }
        }) { values in
            let source = rates[values[0]], sequence = rates[values[1]]
            let frames = Int64(values[2])
            let converted = FrameRate.sequenceFrames(sourceFrames: frames, source: source, sequence: sequence)
            let lhs = frames * source.den * sequence.num
            let step = sequence.den * source.num
            try propertyRequire(converted * step <= lhs && lhs < (converted + 1) * step,
                                "sequence frame rounded past its source")
            let time = (frames * source.den * 1_000_000) / source.num + Int64(values[3])
            let onGrid = FrameRate.floorFrames(us: time, rate: source)
            let denominator = 1_000_000 * source.den
            try propertyRequire(onGrid * denominator <= time * source.num && time * source.num < (onGrid + 1) * denominator,
                                "timeline offset landed on a later frame")
            let text = FrameRate.timeString(frames: frames, rate: source)
            try propertyRequire(text == "\(frames * source.den)/\(source.num)s", "FCPXML lost its denominator")
            try propertyRequire(RationalTime(fcpxml: text)?.isMultiple(of: source.frameDuration) == true,
                                "serialized offset does not lie on its declared grid")
        }
    }

    func testSilenceCutIsIdempotentAcrossRepeatedSourceRanges() {
        let gen = Gen { r in [r.int(10...25), r.int(72...88), r.int(1...4)] }
        forAll(seed: 3102, gen, shrink: { v in
            Shrink.int(v[0], toward: 10).map { [$0, v[1], v[2]] }
                + Shrink.int(v[1], toward: 72).map { [v[0], $0, v[2]] }
                + Shrink.int(v[2], toward: 1).map { [v[0], v[1], $0] }
        }) { v in
            let range = SourceRange(assetId: "audio", sourceSha256: String(repeating: "a", count: 64),
                                    sourceDurationUs: 1_000_000, startUs: 0, endUs: 1_000_000)
            let ranges = (0..<v[2]).map { index in var copy = range; copy.id = "piece-\(index)"; return copy }
            let source = EditDocument(ranges: ranges)
            let peaks: [Float] = (0..<100).map { (v[0]..<v[1]).contains($0) ? 0 : 0.2 }
            let tightened = try AudioGapCleanup.tightening(source, assetID: "audio", durationUs: 1_000_000, peaks: peaks, words: [], settings: .standard)
            let expected: [[Int64]] = (0..<v[2]).flatMap { _ in [[0, Int64(v[0] + 5) * 10_000], [Int64(v[1] - 5) * 10_000, 1_000_000]] }
            try propertyRequire(tightened.ranges.map { [$0.startUs, $0.endUs] } == expected, "speech handles drifted across repeated takes")
            try propertyRequire(Set(tightened.ranges.map(\.id)).count == expected.count, "repeated pieces shared an ID")
            let twice = try AudioGapCleanup.tightening(tightened, assetID: "audio", durationUs: 1_000_000, peaks: peaks, words: [], settings: .standard)
            try propertyRequire(twice == tightened, "running cleanup twice shaved a preserved handle")
        }
    }

    func testLibrarySidecarPathsStayInsideTheirRoot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sidecar-property-\(UUID().uuidString)")
        let library = root.appendingPathComponent("Library")
        let folder = library.appendingPathComponent("Found/next-test")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sibling = root.appendingPathComponent("Library-copy")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: library.appendingPathComponent("Found/next-link"), withDestinationURL: sibling)
        forAll(seed: 3103, Gen.int(1...500), shrink: { Shrink.int($0, toward: 1) }) { n in
            let name = "photo \(n).jpg"
            let local = folder.appendingPathComponent(name)
            let external = sibling.appendingPathComponent(name)
            try Data([1]).write(to: local)
            try Data([2]).write(to: external)
            defer { try? FileManager.default.removeItem(at: local); try? FileManager.default.removeItem(at: external) }
            try propertyRequire(NextLibrarySidecars.safeFile("Found/next-test/\(name)", root: library)?.lastPathComponent == name, "contained path was refused")
            for reference in ["Found/../\(name)", "Found/next-link/\(name)", external.path] {
                try propertyRequire(NextLibrarySidecars.safeFile(reference, root: library) == nil,
                                    "sidecar resolved outside the library: \(reference)")
            }
        }
    }
}
