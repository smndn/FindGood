import AVFoundation
import CoreGraphics
import CutGoodCore
import CutGoodDownloads
import Foundation
import Vision

/// The free half of the shot index (docs/SHOT_LANGUAGE.md §2): finds a clip's shots, scores them with Apple
/// Vision on this Mac, picks the good windows of long ones and frames each clear of logo bugs and captions.
/// Found videos are cut at their edit points by ffmpeg's scene detector over every frame; own footage is one
/// take, split into windows. The tested numbers live in `ShotMath`.
public enum ShotFinder {
    /// Bump to find every clip's shots again (the AI descriptions are kept where a shot's id and times match).
    public static let version = 1
    /// A shot this long or longer is split into its good windows.
    static let windowFrom = 8.0
    /// At most this many samples of one long shot (one a second up to here).
    static let maxSamples = 240

    public struct Result: Sendable {
        public var index: ShotIndex
        /// The middle frame's feature print of each shot, by shot id, kept outside the record (`ShotPrints`).
        public var prints: [String: [Float]]
    }

    /// Finds the shots of a video. `own` is footage from the creator's camera: one take, never cut.
    public static func find(url: URL, media: ShotMedia, own: Bool, coarseChanges: [Double] = []) async throws -> Result {
        let duration = media.durationSeconds
        guard duration > 0.5 else { throw ShotError("Too short to split into shots.") }

        // 1. Cut points, black and frozen stretches.
        var detection = Detection(cuts: [], blacks: [], freezes: [], method: "take")
        if !own {
            if let ffmpeg = DownloadTools.find("ffmpeg") {
                detection = try await detect(ffmpeg, url: url)
            } else {
                detection = Detection(cuts: coarseChanges, blacks: [], freezes: [], method: "frames")
            }
        }
        let spans = ShotMath.spans(duration: duration, cuts: detection.cuts)

        // 2. Samples: a short shot its middle; a medium one three; a long one (or an own take) one a second.
        var plan: [(span: Int, time: Double, middle: Bool)] = []
        for (i, span) in spans.enumerated() {
            let d = span.upperBound - span.lowerBound, mid = span.lowerBound + d / 2
            if d < 1.5 {
                plan.append((i, mid, true))
            } else if d < windowFrom && !own {
                plan.append((i, span.lowerBound + d * 0.15, false)); plan.append((i, mid, true)); plan.append((i, span.lowerBound + d * 0.85, false))
            } else {
                let step = max(1, d / Double(maxSamples))
                var t = span.lowerBound + min(0.5, d / 4), times: [Double] = []
                while t < span.upperBound - 0.3 { times.append(t); t += step }
                if times.isEmpty { times = [mid] }
                let middle = times.indices.min { abs(times[$0] - mid) < abs(times[$1] - mid) } ?? 0
                for (k, t) in times.enumerated() { plan.append((i, t, k == middle)) }
            }
        }
        let frames = try await Frames.read(url: url, times: plan.map(\.time), tolerance: own ? 0.25 : 0.04)

        // 3. Vision on every sample; the full reading (text, faces, subject) on each shot's middle.
        var samples = [[ShotMath.Sample]](repeating: [], count: spans.count)
        var middles: [Int: (image: CGImage, reading: Reading)] = [:]
        for (k, p) in plan.enumerated() {
            try Task.checkCancellation()
            guard let image = frames[k] else { continue }
            let reading = Reading.of(image, full: p.middle)
            samples[p.span].append(ShotMath.Sample(time: p.time, looks: reading.looks, print: reading.print))
            if p.middle { middles[p.span] = (image, reading) }
        }

        // 4. The picture: black bars, then bugs (pixels that never change, text in the same place).
        let ordered = spans.indices.compactMap { middles[$0] }
        let aspect = media.height > 0 ? Double(media.width) / Double(media.height) : 16.0 / 9.0
        let active = Picture.active(ordered.map(\.image))
        // A small solid logo, found by its still pixels, can be painted out (`ShotCleaner`); a wordmark found as text, or
        // a big logo, can only be cropped away (paint smears see-through letters).
        let corners = Picture.stillCorners(ordered.map(\.image), active: active)
        var bugs = corners.map { ShotMath.cornerBug($0, active: active) }
        var unpaintable = zip(corners, bugs).filter { $0.0.area >= ShotCleaner.largest }.map(\.1)
        let marks = corners.filter { $0.area < ShotCleaner.largest }.map(ShotCleaner.paintBox)
        for box in ShotMath.repeatedText(ordered.map(\.reading.text)) where !bugs.contains(where: { $0.overlap(box) > 0 }) {
            bugs.append(ShotMath.textBug(box))
            unpaintable.append(ShotMath.textBug(box))
        }

        // 5. The pieces: each short shot as it is, each long one as its windows.
        var shots: [ShotIndex.Shot] = [], prints: [String: [Float]] = [:]
        var captionedShots = 0
        for (i, span) in spans.enumerated() {
            let d = span.upperBound - span.lowerBound
            let s = samples[i]
            var flags: [String] = []
            if ShotMath.covered(span, by: detection.blacks) > 0.5 { flags.append("black") }
            if ShotMath.covered(span, by: detection.freezes) > 0.6 { flags.append("frozen") }
            if d < ShotMath.shortest { flags.append("short") }
            var jumps: [Double] = []
            for k in s.indices.dropFirst() { jumps.append(ShotMath.distance(s[k - 1].print, s[k].print)) }
            if s.count >= 3, (jumps.max() ?? 0) > ShotMath.viewChange { flags.append("view-change") }
            let motion = jumps.isEmpty ? 0 : jumps.reduce(0, +) / Double(jumps.count)
            // Never past the shot's own edges: a window's last sample is a second before its end.
            let windows = ((d >= windowFrom || own) ? ShotMath.windows(s) : []).compactMap { w -> ClosedRange<Double>? in
                let clipped = max(w.lowerBound, span.lowerBound)...min(w.upperBound, span.upperBound)
                return clipped.upperBound - clipped.lowerBound >= ShotMath.shortest ? clipped : nil
            }
            if windows.isEmpty {
                guard let middle = middles[i] else { continue }
                var shot = piece(id: "s\(i + 1)", range: span, flags: flags, samples: s, motion: motion, middle: middle,
                                 aspect: aspect, active: active, bugs: bugs, unpaintable: unpaintable, marks: marks)
                if !shot.captions.isEmpty { captionedShots += 1 }
                if shot.flags.contains("title") || shot.codeUnusable { shot.use = ShotLanguage.Use.unusable.rawValue }
                shots.append(shot); prints["s\(i + 1)"] = middle.reading.print
            } else {
                // The window's own middle frame, read in full for its framing.
                let mids = windows.map { ($0.lowerBound + $0.upperBound) / 2 }
                let images = try await Frames.read(url: url, times: mids, tolerance: own ? 0.25 : 0.04)
                for (w, window) in windows.enumerated() {
                    guard let image = images[w] ?? middles[i]?.image else { continue }
                    let reading = Reading.of(image, full: true)
                    let inside = s.filter { window.contains($0.time) }
                    var shot = piece(id: "s\(i + 1)w\(w + 1)", range: window, flags: flags.filter { $0 != "view-change" }, samples: inside,
                                     motion: motion, middle: (image, reading), aspect: aspect, active: active, bugs: bugs,
                                     unpaintable: unpaintable, marks: marks)
                    if !shot.captions.isEmpty { captionedShots += 1 }
                    if shot.flags.contains("title") || shot.codeUnusable { shot.use = ShotLanguage.Use.unusable.rawValue }
                    shots.append(shot); prints[shot.id] = reading.print
                }
            }
        }
        // The same picture twice in one clip (a news edit cutting back to one shot): the later is a repeat.
        for (k, shot) in shots.enumerated() {
            guard let hash = UInt64(shot.hash, radix: 16) else { continue }
            for earlier in shots[..<k] where earlier.sameAs == nil {
                guard let other = UInt64(earlier.hash, radix: 16),
                      ShotMath.same(hashA: hash, printA: prints[shot.id], hashB: other, printB: prints[earlier.id]) else { continue }
                shots[k].sameAs = "#" + earlier.id
                shots[k].flags.append("repeat")
                break
            }
        }
        let picture = ShotIndex.Picture(aspect: (aspect * 1000).rounded() / 1000, active: active.rounded, bugs: bugs.map(\.rounded),
                                        captioned: spans.isEmpty ? 0 : (Double(captionedShots) / Double(max(1, shots.count)) * 100).rounded() / 100,
                                        marks: marks.isEmpty ? nil : marks.map(\.rounded))
        let index = ShotIndex(version: version, method: detection.method, cuts: detection.cuts.map { ($0 * 100).rounded() / 100 },
                              picture: picture, shots: shots)
        return Result(index: index, prints: prints)
    }

    /// One shot or window: its scores and its framings.
    static func piece(id: String, range: ClosedRange<Double>, flags: [String], samples: [ShotMath.Sample], motion: Double,
                      middle: (image: CGImage, reading: Reading), aspect: Double, active: FrameRect, bugs: [FrameRect],
                      unpaintable: [FrameRect] = [], marks: [FrameRect] = []) -> ShotIndex.Shot {
        var flags = flags
        var captions: [FrameRect] = []
        for box in middle.reading.text where !bugs.contains(where: { $0.overlap(box) > box.area * 0.3 }) {
            switch ShotMath.textKind(box, active: active) {
            case .captionBand(let band): captions.append(band)
            case .title: if !flags.contains("title") { flags.append("title") }
            case .scene: break
            }
        }
        let avoid = bugs + captions
        let subject = middle.reading.subject
        func crop(_ c: (rect: FrameRect, zoom: Double)?, aspect cropAspect: Double) -> ShotIndex.Crop? {
            c.map { ShotIndex.Crop(rect: $0.rect, aspect: (cropAspect * 100).rounded() / 100, keeps: ((($0.rect.area / max(0.0001, active.area)) * 100).rounded() / 100)) }
        }
        let own = active.w * aspect / max(0.0001, active.h)
        let any = ShotMath.anyShape(frameAspect: aspect, active: active, avoid: avoid, subject: subject)
        let framing = ShotIndex.Framing(
            any: any.map { ShotIndex.Crop(rect: $0.rect, aspect: $0.aspect, keeps: ((($0.rect.area / max(0.0001, active.area)) * 100).rounded() / 100)) },
            keep: crop(ShotMath.cropKeepingSubjectIfPossible(aspect: own, frameAspect: aspect, active: active, avoid: avoid, subject: subject), aspect: own),
            fill: crop(ShotMath.cropKeepingSubjectIfPossible(aspect: 16 / 9, frameAspect: aspect, active: active, avoid: avoid, subject: subject), aspect: 16 / 9),
            vertical: crop(ShotMath.crop(aspect: 9 / 16, frameAspect: aspect, active: active, avoid: avoid, subject: subject), aspect: 9 / 16),
            paintOut: !marks.isEmpty && unpaintable.isEmpty,
            clean: marks.isEmpty ? nil : ShotMath.anyShape(frameAspect: aspect, active: active, avoid: unpaintable + captions, subject: subject).map {
                ShotIndex.Crop(rect: $0.rect, aspect: $0.aspect, keeps: ((($0.rect.area / max(0.0001, active.area)) * 100).rounded() / 100))
            })
        let looks = samples.map(\.looks).sorted()
        func r(_ v: Double, _ places: Double = 1000) -> Double { (v * places).rounded() / places }
        return ShotIndex.Shot(id: id, start: r(range.lowerBound, 100), end: r(range.upperBound, 100), flags: flags,
                              looks: r(looks.isEmpty ? middle.reading.looks : looks[looks.count / 2]), sharp: middle.reading.sharp.rounded(),
                              motion: r(motion), hash: String(middle.reading.hash, radix: 16), captions: captions.map(\.rounded),
                              face: r(middle.reading.face), subject: subject?.rounded, framing: framing)
    }

    // MARK: ffmpeg

    struct Detection: Sendable {
        var cuts: [Double]
        var blacks: [ClosedRange<Double>]
        var freezes: [ClosedRange<Double>]
        var method: String
    }

    /// Every frame at 320 px through ffmpeg's scene, black and freeze detectors: 4–60× real time on an M4.
    static func detect(_ ffmpeg: URL, url: URL) async throws -> Detection {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-cuts-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: log) }
        let arguments = ["-nostdin", "-hide_banner", "-nostats", "-hwaccel", "videotoolbox", "-i", url.path, "-an",
                         "-vf", "scale=320:-2,scdet=threshold=8,blackdetect=d=0.2:pix_th=0.10,freezedetect=n=-50dB:d=1.5", "-f", "null", "-"]
        try await run(ffmpeg, arguments, stderr: log)
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return parse(text)
    }

    /// The detectors' lines from ffmpeg's log.
    static func parse(_ log: String) -> Detection {
        func numbers(_ pattern: String) -> [Double] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            return re.matches(in: log, range: NSRange(log.startIndex..., in: log)).compactMap { m in
                Range(m.range(at: 1), in: log).flatMap { Double(log[$0]) }
            }
        }
        let cuts = numbers(#"lavfi\.scd\.time: ([0-9.]+)"#)
        let blackStarts = numbers(#"black_start:([0-9.]+)"#), blackEnds = numbers(#"black_end:([0-9.]+)"#)
        let freezeStarts = numbers(#"freeze_start: ([0-9.]+)"#), freezeEnds = numbers(#"freeze_end: ([0-9.]+)"#)
        let blacks = zip(blackStarts, blackEnds).filter { $0 <= $1 }.map { $0...$1 }
        var freezes = zip(freezeStarts, freezeEnds).filter { $0 <= $1 }.map { $0...$1 }
        // A freeze still running at the end has no end line.
        if freezeStarts.count > freezeEnds.count, let last = freezeStarts.last { freezes.append(last...(last + 3600)) }
        return Detection(cuts: cuts, blacks: blacks, freezes: freezes, method: "ffmpeg")
    }

    private static func run(_ executable: URL, _ arguments: [String], stderr: URL) async throws {
        FileManager.default.createFile(atPath: stderr.path, contents: nil)
        let handle = try FileHandle(forWritingTo: stderr)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = handle
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        let box = Stoppable(process)
        try await BlockingWork.run(onCancel: { box.stop() }) { cancellation in
            // Exit is signalled from Process's own queue (see `FFmpeg.decodeAudio`); checked every second.
            while exited.wait(timeout: .now() + 1) == .timedOut { try cancellation.check() }
        }
        if process.terminationStatus != 0 { throw ShotError("ffmpeg could not read the clip's pictures.") }
    }

    private final class Stoppable: @unchecked Sendable {
        let process: Process
        init(_ process: Process) { self.process = process }
        func stop() { if process.isRunning { process.terminate() } }
    }

    // MARK: Frames

    enum Frames {
        /// The frames at `times` (640 px at most), nil where one can't be decoded.
        static func read(url: URL, times: [Double], tolerance: Double) async throws -> [CGImage?] {
            guard !times.isEmpty else { return [] }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 640, height: 640)
            let slack = CMTime(seconds: tolerance, preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = slack
            generator.requestedTimeToleranceAfter = slack
            let requested = times.map { CMTime(seconds: $0, preferredTimescale: 600) }
            var byTime: [Int64: CGImage] = [:]
            for await result in generator.images(for: requested) {
                try Task.checkCancellation()
                if let image = try? result.image { byTime[result.requestedTime.convertScale(600, method: .roundHalfAwayFromZero).value] = image }
            }
            return requested.map { byTime[$0.convertScale(600, method: .roundHalfAwayFromZero).value] }
        }
    }

    // MARK: Vision

    /// What Vision and a little arithmetic make of one frame.
    struct Reading {
        var looks: Double
        var print: [Float]
        var sharp: Double
        var hash: UInt64
        /// Full readings only.
        var text: [FrameRect] = []
        var face: Double = 0
        var subject: FrameRect?

        static func of(_ image: CGImage, full: Bool) -> Reading {
            let handler = VNImageRequestHandler(cgImage: image)
            let aesthetics = VNCalculateImageAestheticsScoresRequest()
            let print = VNGenerateImageFeaturePrintRequest()
            var requests: [VNRequest] = [aesthetics, print]
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .fast
            text.usesLanguageCorrection = false
            let faces = VNDetectFaceRectanglesRequest()
            let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
            if full { requests += [text, faces, saliency] }
            try? handler.perform(requests)
            var reading = Reading(looks: Double(aesthetics.results?.first?.overallScore ?? 0),
                                  print: print.results?.first.map(vector) ?? [], sharp: Pixels.sharpness(image), hash: Pixels.hash(image))
            guard full else { return reading }
            // Vision's boxes are bottom-left; ours are top-left.
            reading.text = (text.results ?? []).filter { $0.confidence > 0.3 }.map {
                FrameRect(x: $0.boundingBox.minX, y: 1 - $0.boundingBox.maxY, w: $0.boundingBox.width, h: $0.boundingBox.height)
            }
            reading.face = (faces.results ?? []).map { Double($0.boundingBox.width * $0.boundingBox.height) }.max() ?? 0
            if let box = saliency.results?.first?.salientObjects?.first?.boundingBox {
                reading.subject = FrameRect(x: box.minX, y: 1 - box.maxY, w: box.width, h: box.height)
            }
            return reading
        }

        static func vector(_ o: VNFeaturePrintObservation) -> [Float] {
            let count = o.elementCount
            if o.elementType == .float { return o.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self).prefix(count)) } }
            return o.data.withUnsafeBytes { $0.bindMemory(to: Double.self).prefix(count).map { Float($0) } }
        }
    }

    enum Pixels {
        /// Grey pixels of `image` drawn at `w`×`h`.
        static func grey(_ image: CGImage, w: Int, h: Int) -> [UInt8] {
            var px = [UInt8](repeating: 0, count: w * h)
            px.withUnsafeMutableBytes { raw in
                guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
                ctx.interpolationQuality = .medium
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            return px
        }

        /// Variance of the Laplacian on a 320 px grey copy.
        static func sharpness(_ image: CGImage) -> Double {
            let w = 320, h = max(3, Int(Double(image.height) * 320 / Double(max(1, image.width))))
            let px = grey(image, w: w, h: h)
            var sum = 0.0, sum2 = 0.0, n = 0.0
            for y in 1..<(h - 1) {
                for x in 1..<(w - 1) {
                    let i = y * w + x
                    let l = 4 * Double(px[i]) - Double(px[i - 1]) - Double(px[i + 1]) - Double(px[i - w]) - Double(px[i + w])
                    sum += l; sum2 += l * l; n += 1
                }
            }
            guard n > 0 else { return 0 }
            let mean = sum / n
            return sum2 / n - mean * mean
        }

        static func hash(_ image: CGImage) -> UInt64 { ShotMath.differenceHash(grey9x8: grey(image, w: 9, h: 8)) }
    }

    // MARK: The picture

    enum Picture {
        /// Luminance of each frame at 128 px wide.
        static func luminance(_ images: [CGImage], width gw: Int = 128) -> (w: Int, h: Int, frames: [[Double]])? {
            guard let first = images.first else { return nil }
            let gh = max(1, Int(Double(gw) * Double(first.height) / Double(max(1, first.width))))
            return (gw, gh, images.map { grey($0, gw, gh) })
        }

        private static func grey(_ image: CGImage, _ w: Int, _ h: Int) -> [Double] { Pixels.grey(image, w: w, h: h).map(Double.init) }

        private static func stats(_ frames: [[Double]]) -> (mean: [Double], sd: [Double]) {
            let n = Double(frames.count), count = frames.first?.count ?? 0
            var mean = [Double](repeating: 0, count: count), sd = mean
            for f in frames { for i in f.indices { mean[i] += f[i] / n } }
            for f in frames { for i in f.indices { sd[i] += (f[i] - mean[i]) * (f[i] - mean[i]) / n } }
            return (mean, sd.map { $0.squareRoot() })
        }

        /// The picture inside black bars that stay dark in every shot (three shots or more to tell).
        static func active(_ images: [CGImage]) -> FrameRect {
            guard images.count >= 3, let l = luminance(images) else { return .whole }
            let (mean, sd) = stats(l.frames)
            func dark(_ i: Int) -> Bool { mean[i] < 22 && sd[i] < 10 }
            func colDark(_ x: Int) -> Bool { (0..<l.h).allSatisfy { dark($0 * l.w + x) } }
            func rowDark(_ y: Int) -> Bool { (0..<l.w).allSatisfy { dark(y * l.w + $0) } }
            var left = 0, right = l.w - 1, top = 0, bottom = l.h - 1
            while left < l.w / 3 && colDark(left) { left += 1 }
            while right > l.w * 2 / 3 && colDark(right) { right -= 1 }
            while top < l.h / 3 && rowDark(top) { top += 1 }
            while bottom > l.h * 2 / 3 && rowDark(bottom) { bottom -= 1 }
            return FrameRect(x: Double(left) / Double(l.w), y: Double(top) / Double(l.h),
                             w: Double(right - left + 1) / Double(l.w), h: Double(bottom - top + 1) / Double(l.h))
        }

        /// In each corner of the picture, the box of bright pixels that hardly change across shots (six shots or more).
        static func stillCorners(_ images: [CGImage], active: FrameRect) -> [FrameRect] {
            guard images.count >= 6, let l = luminance(images) else { return [] }
            let (mean, sd) = stats(l.frames)
            let left = Int(active.x * Double(l.w)), right = min(l.w - 1, Int(active.maxX * Double(l.w)) - 1)
            let top = Int(active.y * Double(l.h)), bottom = min(l.h - 1, Int(active.maxY * Double(l.h)) - 1)
            let cw = Int(Double(right - left) * 0.22), ch = Int(Double(bottom - top) * 0.22)
            guard cw > 2, ch > 2 else { return [] }
            // "Hardly change" is relative to how much the whole picture changes from shot to shot: flickering film
            // moves a logo's pixels too (the Pathé rooster), just far less than the pictures under it.
            var inside: [Double] = []
            for y in top...bottom { for x in left...right { inside.append(sd[y * l.w + x]) } }
            inside.sort()
            let still = max(9, 0.3 * (inside.isEmpty ? 0 : inside[inside.count / 2]))
            var boxes: [FrameRect] = []
            for (x0, y0) in [(left, top), (right - cw, top), (left, bottom - ch), (right - cw, bottom - ch)] {
                var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1, count = 0
                for y in y0...(y0 + ch) {
                    for x in x0...(x0 + cw) where sd[y * l.w + x] < still && mean[y * l.w + x] > 30 {
                        count += 1; minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                    }
                }
                guard count >= 4 else { continue }
                boxes.append(FrameRect(x: Double(minX - 1) / Double(l.w), y: Double(minY - 1) / Double(l.h),
                                       w: Double(maxX - minX + 3) / Double(l.w), h: Double(maxY - minY + 3) / Double(l.h)))
            }
            return boxes
        }
    }
}
