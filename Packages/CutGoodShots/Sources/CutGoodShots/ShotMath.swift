import Foundation

// The shot index's arithmetic (docs/SHOT_LANGUAGE.md): shots from cut times, good windows inside long takes,
// clean crops round logo bugs and captions, and duplicate families. Pure, so it is tested without media;
// `ShotFinder` supplies the cut times, frames and Vision readings. The numbers come from the shot test of
// 10 October 2026 (35 minutes of overlay downloads, archive film and own takes).

/// A rectangle in fractions of the frame, origin top left.
public struct FrameRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }

    public static let whole = FrameRect(x: 0, y: 0, w: 1, h: 1)
    public var maxX: Double { x + w }
    public var maxY: Double { y + h }
    public var area: Double { w * h }
    public func intersects(_ o: FrameRect) -> Bool { x < o.maxX && o.x < maxX && y < o.maxY && o.y < maxY }
    public func overlap(_ o: FrameRect) -> Double {
        max(0, min(maxX, o.maxX) - max(x, o.x)) * max(0, min(maxY, o.maxY) - max(y, o.y))
    }
    /// Grown by `by` on every side, kept inside the frame.
    public func grown(_ by: Double) -> FrameRect {
        let x0 = max(0, x - by), y0 = max(0, y - by)
        return FrameRect(x: x0, y: y0, w: min(1, maxX + by) - x0, h: min(1, maxY + by) - y0)
    }
    /// Rounded to 1/1000, so records stay small and stable.
    public var rounded: FrameRect {
        func r(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        return FrameRect(x: r(x), y: r(y), w: r(w), h: r(h))
    }
}

public enum ShotMath {
    // MARK: Shots from cuts

    /// ffmpeg's scene detector fires on neighbouring frames of one cut; cuts closer than this merge.
    public static let cutMerge = 0.3
    /// Shorter than this is a flash or a transition, not a shot anyone would use.
    public static let shortest = 1.2

    /// The stretches between cuts, covering the whole clip. Cuts within `cutMerge` of each other, or of either
    /// end, are one cut.
    public static func spans(duration: Double, cuts: [Double]) -> [ClosedRange<Double>] {
        guard duration > 0 else { return [] }
        var bounds = [0.0]
        for cut in cuts.sorted() where cut > cutMerge && cut < duration - cutMerge {
            if cut - bounds.last! >= cutMerge { bounds.append(cut) }
        }
        bounds.append(duration)
        return zip(bounds, bounds.dropFirst()).map { $0...$1 }
    }

    /// Share of `range` covered by `ranges` (black stretches, frozen stretches).
    public static func covered(_ range: ClosedRange<Double>, by ranges: [ClosedRange<Double>]) -> Double {
        let length = range.upperBound - range.lowerBound
        guard length > 0 else { return 0 }
        let inside = ranges.reduce(0.0) { $0 + max(0, min(range.upperBound, $1.upperBound) - max(range.lowerBound, $1.lowerBound)) }
        return min(1, inside / length)
    }

    // MARK: Feature prints

    /// Euclidean distance between two Vision feature prints (revision 2: 768 floats). 9 when either is missing.
    public static func distance(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 9 }
        var sum: Float = 0
        for i in a.indices { let d = a[i] - b[i]; sum += d * d }
        return Double(sum.squareRoot())
    }

    /// Between consecutive samples a second apart, a distance above this is a new view: a dissolve or a soft cut
    /// the cut detector missed, or a whip pan. Consecutive seconds of one view measured 0.15–0.33 in the test.
    public static let viewChange = 0.6
    /// Two shots' middle frames closer than this are the same picture (a re-upload, a repeated shot).
    public static let sameShot = 0.25
    /// Two windows of one take closer than this show the same view, so only the better is kept.
    public static let sameView = 0.4

    // MARK: Good windows inside long takes

    /// A sample of a long take: its time, Vision's aesthetics score (−1…1) and its feature print.
    public struct Sample: Equatable, Sendable {
        public var time: Double
        public var looks: Double
        public var print: [Float]
        public init(time: Double, looks: Double, print: [Float]) { self.time = time; self.looks = looks; self.print = print }
    }

    /// Up to `limit` good stretches of a take sampled about a second apart: each 5–10 samples long, better looking
    /// than most of the take, with no change of view inside it, and showing a different view from the others.
    /// Looks are compared within the take only, since archive film scores low against modern footage.
    public static func windows(_ samples: [Sample], limit: Int = 5, length: Int = 5, longest: Int = 10) -> [ClosedRange<Double>] {
        guard samples.count >= length + 1 else { return [] }
        let looks = samples.map(\.looks)
        let sorted = looks.sorted()
        let bar = max(sorted[sorted.count / 2], sorted[Int(Double(sorted.count) * 0.4)])
        var breaks = Set<Int>()
        for i in samples.indices.dropFirst() where distance(samples[i - 1].print, samples[i].print) > viewChange { breaks.insert(i) }
        var used = [Bool](repeating: false, count: samples.count)
        var picked: [(lo: Int, hi: Int)] = []
        while picked.count < limit {
            var best: (start: Int, score: Double)?
            for start in 0...(samples.count - length) {
                let range = start..<(start + length)
                if range.contains(where: { used[$0] }) || ((start + 1)..<(start + length)).contains(where: breaks.contains) { continue }
                let middle = samples[start + length / 2].print
                if picked.contains(where: { distance(samples[($0.lo + $0.hi) / 2].print, middle) < sameView }) { continue }
                let score = looks[range].reduce(0, +) / Double(length)
                if score > (best?.score ?? -.infinity) { best = (start, score) }
            }
            guard let found = best, found.score >= bar else { break }
            var lo = found.start, hi = found.start + length - 1
            while hi - lo + 1 < longest {
                if hi + 1 < samples.count, !used[hi + 1], !breaks.contains(hi + 1), looks[hi + 1] >= bar { hi += 1; continue }
                if lo > 0, !used[lo - 1], !breaks.contains(lo), looks[lo - 1] >= bar { lo -= 1; continue }
                break
            }
            for i in max(0, lo - 1)...min(samples.count - 1, hi + 1) { used[i] = true }
            picked.append((lo, hi))
        }
        let step = samples.count > 1 ? samples[1].time - samples[0].time : 1
        return picked.sorted { $0.lo < $1.lo }.map { samples[$0.lo].time...(samples[$0.hi].time + step) }
    }

    // MARK: Framing

    /// The largest crop of pixel `aspect` inside `active` that touches nothing in `avoid` and keeps at least 85 %
    /// of `subject`, nearest the subject's centre, and how far it punches in (1 = as big as `active` allows at
    /// that aspect). Nil when nothing fits at 55 % of that size or more. `frameAspect` is the frame's pixel aspect.
    public static func crop(aspect: Double, frameAspect: Double, active: FrameRect, avoid: [FrameRect], subject: FrameRect?) -> (rect: FrameRect, zoom: Double)? {
        let fa = aspect / frameAspect
        let fullW = min(active.w, active.h * fa), fullH = fullW / fa
        guard fullW > 0, fullH > 0 else { return nil }
        let target = subject.map { ($0.x + $0.w / 2, $0.y + $0.h / 2) } ?? (active.x + active.w / 2, active.y + active.h / 2)
        var scale = 1.0
        while scale >= 0.55 {
            let w = fullW * scale, h = fullH * scale
            var best: (FrameRect, Double)?
            let steps = 40
            for yi in 0...steps {
                let y = active.y + (active.h - h) * Double(yi) / Double(steps)
                for xi in 0...steps {
                    let x = active.x + (active.w - w) * Double(xi) / Double(steps)
                    let r = FrameRect(x: x, y: y, w: w, h: h)
                    if avoid.contains(where: r.intersects) { continue }
                    if let subject, subject.area > 0, r.overlap(subject) / subject.area < 0.85 { continue }
                    let d = hypot(x + w / 2 - target.0, (y + h / 2 - target.1) / fa)
                    if d < (best?.1 ?? .infinity) { best = (r, d) }
                }
            }
            if let best { return (best.0.rounded, ((1 / scale) * 100).rounded() / 100) }
            scale -= 0.01
        }
        return nil
    }

    /// `crop`, falling back to ignoring the subject when no crop keeps it.
    public static func cropKeepingSubjectIfPossible(aspect: Double, frameAspect: Double, active: FrameRect, avoid: [FrameRect], subject: FrameRect?) -> (rect: FrameRect, zoom: Double)? {
        crop(aspect: aspect, frameAspect: frameAspect, active: active, avoid: avoid, subject: subject)
            ?? (subject == nil ? nil : crop(aspect: aspect, frameAspect: frameAspect, active: active, avoid: avoid, subject: nil))
    }

    /// The clean rectangle of any shape from 1.2:1 to 2.4:1 that keeps the most picture. Overlays sit over the
    /// timelapse at 85 %, so nothing fills round them and the shape needn't be 16:9 (Simon, 10 October 2026).
    public static func anyShape(frameAspect: Double, active: FrameRect, avoid: [FrameRect], subject: FrameRect?) -> (rect: FrameRect, aspect: Double)? {
        // The picture's own shape first, so a clean picture keeps all of it; then 1.2:1 to 2.4:1.
        let own = active.w * frameAspect / max(0.0001, active.h)
        var shapes = [own]
        var aspect = 1.2
        while aspect <= 2.401 { shapes.append(aspect); aspect += 0.05 }
        var best: (FrameRect, Double)?
        for shape in shapes where (1.0...3.0).contains(shape) {
            if let c = cropKeepingSubjectIfPossible(aspect: shape, frameAspect: frameAspect, active: active, avoid: avoid, subject: subject),
               c.rect.area > (best?.0.area ?? 0) + 0.005 {
                best = (c.rect, (shape * 100).rounded() / 100)
            }
        }
        return best
    }

    /// A logo found from pixels that never change is only its steadiest part (film flicker hides the rest), so it
    /// is run out to its corner of the picture and its reach inwards doubled, by at most 12 % more of the frame.
    /// Text found in the same place across shots is measured exactly and only gets a small margin (`textBug`).
    public static func cornerBug(_ box: FrameRect, active: FrameRect) -> FrameRect {
        var x0 = box.x, x1 = box.maxX, y0 = box.y, y1 = box.maxY
        if (x0 + x1) / 2 > active.x + active.w / 2 {
            x1 = active.maxX; x0 = max(active.x, active.maxX - min(2 * (active.maxX - x0), active.maxX - x0 + 0.12))
        } else {
            x0 = active.x; x1 = min(active.maxX, active.x + min(2 * (x1 - active.x), x1 - active.x + 0.12))
        }
        if (y0 + y1) / 2 > active.y + active.h / 2 {
            y1 = active.maxY; y0 = max(active.y, active.maxY - min(2 * (active.maxY - y0), active.maxY - y0 + 0.12))
        } else {
            y0 = active.y; y1 = min(active.maxY, active.y + min(2 * (y1 - active.y), y1 - active.y + 0.12))
        }
        return FrameRect(x: x0, y: y0, w: x1 - x0, h: y1 - y0)
    }

    /// The margin round a bug read as text: a see-through wordmark's edges fade, and a sliver survived without it.
    public static func textBug(_ box: FrameRect) -> FrameRect { box.grown(0.02) }

    /// What a line of text on the picture is, from where it sits in the active picture: a caption (the band from
    /// it to the nearer edge must go), a title card, or ordinary text in the scene (a livery, a sign) to leave.
    public enum TextKind: Equatable, Sendable { case captionBand(FrameRect), title, scene }

    public static func textKind(_ box: FrameRect, active: FrameRect) -> TextKind {
        let rel = (box.y - active.y) / active.h, relBottom = (box.maxY - active.y) / active.h
        if box.w >= 0.12 && relBottom > 0.6 && rel > 0.4 {
            return .captionBand(FrameRect(x: active.x, y: box.y - 0.015, w: active.w, h: active.maxY - box.y + 0.015))
        }
        if box.w >= 0.12 && rel < 0.18 {
            return .captionBand(FrameRect(x: active.x, y: active.y, w: active.w, h: box.maxY - active.y + 0.015))
        }
        return box.h > 0.07 ? .title : .scene
    }

    /// Text boxes that sit in the same place in at least a third of a video's shots (6 or more shots): a channel's
    /// wordmark, not a caption. One box per place.
    public static func repeatedText(_ perShot: [[FrameRect]]) -> [FrameRect] {
        guard perShot.count >= 6 else { return [] }
        var found: [FrameRect] = []
        for box in perShot.flatMap({ $0 }) where box.w < 0.3 {
            let cx = box.x + box.w / 2, cy = box.y + box.h / 2
            let shots = perShot.filter { $0.contains { abs($0.x + $0.w / 2 - cx) < 0.03 && abs($0.y + $0.h / 2 - cy) < 0.03 } }.count
            guard Double(shots) >= Double(perShot.count) / 3, !found.contains(where: { $0.overlap(box) > 0 }) else { continue }
            found.append(box)
        }
        return found
    }

    // MARK: Duplicate families

    /// A 64-bit difference hash of a 9×8 grey thumbnail (row-major, 72 bytes): bit set where a pixel is brighter
    /// than its right-hand neighbour. Cheap to keep in a sidecar and to compare across a whole library; a feature
    /// print then confirms a near match.
    public static func differenceHash(grey9x8 px: [UInt8]) -> UInt64 {
        guard px.count >= 72 else { return 0 }
        var hash: UInt64 = 0, bit: UInt64 = 1
        for row in 0..<8 {
            for col in 0..<8 {
                if px[row * 9 + col] > px[row * 9 + col + 1] { hash |= bit }
                bit <<= 1
            }
        }
        return hash
    }

    public static func hamming(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }
    /// Hashes this close are worth confirming with feature prints.
    public static let hashNear = 14

    /// Whether two shots are the same picture: near hashes, then near feature prints when both have one.
    public static func same(hashA: UInt64, printA: [Float]?, hashB: UInt64, printB: [Float]?) -> Bool {
        guard hamming(hashA, hashB) <= hashNear else { return false }
        guard let printA, let printB, !printA.isEmpty, !printB.isEmpty else { return hamming(hashA, hashB) <= 6 }
        return distance(printA, printB) < sameShot
    }
}
