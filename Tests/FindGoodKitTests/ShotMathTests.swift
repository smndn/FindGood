import XCTest
@testable import FindGoodKit
@testable import CutGoodShots

final class ShotMathTests: XCTestCase {
    func testSpansMergeNeighbouringCutsAndCoverTheClip() {
        // ffmpeg fires on two neighbouring frames of one cut (6.44 and 6.48 in the test video).
        let spans = ShotMath.spans(duration: 20, cuts: [6.44, 6.48, 7.16, 12.08, 12.12, 19.9])
        XCTAssertEqual(spans.map(\.lowerBound), [0, 6.44, 7.16, 12.08])
        XCTAssertEqual(spans.last?.upperBound, 20)
        XCTAssertEqual(ShotMath.spans(duration: 5, cuts: []), [0...5])
    }

    func testCoveredShare() {
        XCTAssertEqual(ShotMath.covered(0...10, by: [2...4, 9...12]), 0.3, accuracy: 1e-9)
        XCTAssertEqual(ShotMath.covered(0...10, by: []), 0)
    }

    private func print(_ seed: Float) -> [Float] { (0..<8).map { _ in seed } }

    func testWindowsAreGoodDistinctAndAvoidViewChanges() {
        // 30 seconds: views A (0–9), B (10–19), C (20–29); a bad patch at 5–8; B looks best.
        var samples: [ShotMath.Sample] = []
        for t in 0..<30 {
            let view: Float = t < 10 ? 0 : (t < 20 ? 1 : 2)
            let looks = (5...8).contains(t) ? -0.5 : (view == 1 ? 0.6 : 0.4)
            samples.append(.init(time: Double(t), looks: looks, print: print(view)))
        }
        let windows = ShotMath.windows(samples)
        XCTAssertFalse(windows.isEmpty)
        // No window crosses a change of view or the bad patch.
        for w in windows {
            let views = Set(samples.filter { w.contains($0.time) && $0.time < w.upperBound }.map { $0.print[0] })
            XCTAssertEqual(views.count, 1, "\(w) spans views \(views)")
            XCTAssertFalse((5.0...8.0).overlaps(w.lowerBound...(w.upperBound - 1)), "\(w) includes the bad patch")
        }
        // One window per view at most, best (B) included.
        XCTAssertLessThanOrEqual(windows.count, 3)
        XCTAssertTrue(windows.contains { $0.lowerBound >= 10 && $0.upperBound <= 20 })
        // Windows are 5–10 seconds.
        for w in windows { XCTAssertTrue((5...10).contains(w.upperBound - w.lowerBound), "\(w)") }
    }

    func testCropAvoidsBugAndCaptionsKeepingTheSubject() {
        let bug = FrameRect(x: 0.9, y: 0.05, w: 0.06, h: 0.08)
        let captions = FrameRect(x: 0, y: 0.8, w: 1, h: 0.2)
        let subject = FrameRect(x: 0.3, y: 0.3, w: 0.3, h: 0.3)
        let c = ShotMath.crop(aspect: 16 / 9, frameAspect: 16 / 9, active: .whole, avoid: [bug, captions], subject: subject)
        XCTAssertNotNil(c)
        guard let c else { return }
        XCTAssertFalse(c.rect.intersects(bug)); XCTAssertFalse(c.rect.intersects(captions))
        XCTAssertGreaterThanOrEqual(c.rect.overlap(subject) / subject.area, 0.85)
        XCTAssertEqual(c.rect.w / c.rect.h, 1, accuracy: 0.02, "16:9 in a 16:9 frame is square in fractions")
        XCTAssertGreaterThan(c.zoom, 1.2)
    }

    func testFourByThreeInAPillarboxKeepsItsShapeWithoutZoom() {
        // A 4:3 picture in a 16:9 frame: active is the middle 75 %.
        let active = FrameRect(x: 0.125, y: 0, w: 0.75, h: 1)
        let keep = ShotMath.crop(aspect: 4 / 3, frameAspect: 16 / 9, active: active, avoid: [], subject: nil)
        XCTAssertEqual(keep?.zoom, 1)
        XCTAssertEqual(keep?.rect.w ?? 0, 0.75, accuracy: 0.001)
        let fill = ShotMath.crop(aspect: 16 / 9, frameAspect: 16 / 9, active: active, avoid: [], subject: nil)
        XCTAssertEqual(fill?.rect.h ?? 0, 0.75, accuracy: 0.001, "filling 16:9 from 4:3 keeps three quarters of the height")
    }

    func testAnyShapeKeepsMoreThanSixteenNine() {
        let captions = FrameRect(x: 0, y: 0.78, w: 1, h: 0.22)
        let fill = ShotMath.crop(aspect: 16 / 9, frameAspect: 16 / 9, active: .whole, avoid: [captions], subject: nil)!
        let any = ShotMath.anyShape(frameAspect: 16 / 9, active: .whole, avoid: [captions], subject: nil)!
        XCTAssertGreaterThan(any.rect.area, fill.rect.area)
        XCTAssertGreaterThan(any.aspect, 16 / 9)
        XCTAssertFalse(any.rect.intersects(captions))
    }

    func testCornerBugRunsToItsCorner() {
        // The Pathé rooster: only its steadiest middle was found.
        let found = FrameRect(x: 0.93, y: 0.094, w: 0.03, h: 0.042)
        let bug = ShotMath.cornerBug(found, active: .whole)
        XCTAssertEqual(bug.maxX, 1, accuracy: 1e-9)
        XCTAssertEqual(bug.y, 0, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(bug.x, 0.89, "the whole logo reaches about 0.885")
        XCTAssertGreaterThanOrEqual(bug.maxY, 0.24, "the PATHÉ word ends about 0.24 down")
    }

    func testTextKinds() {
        let active = FrameRect.whole
        if case .captionBand(let band) = ShotMath.textKind(FrameRect(x: 0.05, y: 0.82, w: 0.6, h: 0.06), active: active) {
            XCTAssertEqual(band.maxY, 1, accuracy: 1e-9)
            XCTAssertLessThan(band.y, 0.82)
        } else { XCTFail("a wide line near the bottom is a caption") }
        XCTAssertEqual(ShotMath.textKind(FrameRect(x: 0.3, y: 0.4, w: 0.4, h: 0.1), active: active), .title)
        XCTAssertEqual(ShotMath.textKind(FrameRect(x: 0.4, y: 0.5, w: 0.08, h: 0.03), active: active), .scene, "a livery or a sign stays")
    }

    func testRepeatedTextIsAWordmark() {
        let wordmark = FrameRect(x: 0.86, y: 0.02, w: 0.09, h: 0.05)
        var shots = (0..<9).map { i in i % 2 == 0 ? [wordmark] : [] }
        shots[1] = [FrameRect(x: 0.1, y: 0.85, w: 0.6, h: 0.05)]
        XCTAssertEqual(ShotMath.repeatedText(shots), [wordmark])
        XCTAssertEqual(ShotMath.repeatedText(Array(shots.prefix(4))), [], "too few shots to tell")
    }

    func testDifferenceHashAndSameness() {
        let ramp = (0..<72).map { UInt8(($0 % 9) * 20) }       // brighter to the right: no bits
        let flipped = (0..<72).map { UInt8((8 - $0 % 9) * 20) } // brighter to the left: all bits
        XCTAssertEqual(ShotMath.differenceHash(grey9x8: ramp), 0)
        XCTAssertEqual(ShotMath.differenceHash(grey9x8: flipped), .max)
        XCTAssertTrue(ShotMath.same(hashA: 0, printA: [0, 0], hashB: 1, printB: [0.1, 0]))
        XCTAssertFalse(ShotMath.same(hashA: 0, printA: [0, 0], hashB: 1, printB: [1, 0]), "near hash, different picture")
        XCTAssertFalse(ShotMath.same(hashA: 0, printA: nil, hashB: .max, printB: nil))
    }
}

extension ShotMathTests {
    func testAnyShapeKeepsACleanPictureWhole() {
        let whole = ShotMath.anyShape(frameAspect: 16 / 9, active: .whole, avoid: [], subject: nil)
        XCTAssertEqual(whole?.rect.area ?? 0, 1, accuracy: 0.001, "16:9 is tried as itself, not as 1.75 or 1.8")
        // A pillarboxed 4:3 film: its picture, bars cut away.
        let active = FrameRect(x: 0.125, y: 0, w: 0.75, h: 1)
        let film = ShotMath.anyShape(frameAspect: 16 / 9, active: active, avoid: [], subject: nil)
        XCTAssertEqual(film?.rect.area ?? 0, 0.75, accuracy: 0.001)
        XCTAssertEqual(film?.aspect ?? 0, 1.33, accuracy: 0.01)
    }
}
