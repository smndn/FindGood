import Foundation

/// An exact frame rate as a rational number of frames per second, e.g. 30000/1001
/// for 29.97. Final Cut's time grid is rational; a `Double` rate is never used for
/// arithmetic that ends up in an FCPXML document.
public struct RationalRate: Codable, Equatable, Hashable, Sendable, CustomStringConvertible {
    /// Frames.
    public var num: Int64
    /// Per this many seconds.
    public var den: Int64
    public init(num: Int64, den: Int64) { self.num = num; self.den = den }
    public var fps: Double { den == 0 ? 0 : Double(num) / Double(den) }
    public var description: String { den == 1 ? "\(num)" : "\(num)/\(den)" }
    public func validate() throws {
        try Contract.require(num > 0 && den > 0 && num <= 1_000_000 && den <= 1_000_000, "Invalid frame rate.")
    }
}

/// A clip's embedded start timecode as the number of real frames at the clip's own
/// rate since 00:00:00:00, with drop-frame numbering already removed. So at 30000/1001,
/// `00:01:00;02` is 1800 frames, which is 3003/50 s. `dropFrame` records how the
/// timecode was written, for display and for FCPXML's `tcFormat`.
public struct TimecodeStart: Codable, Equatable, Hashable, Sendable {
    public var frames: Int64
    public var dropFrame: Bool
    public init(frames: Int64, dropFrame: Bool) { self.frames = frames; self.dropFrame = dropFrame }
}

extension RationalRate {
    /// Lowest terms. Final Cut's time strings are written from the reduced rate, so
    /// `60/2` and `30/1` produce the same document.
    public var reduced: RationalRate {
        let g = FrameRate.gcd(num, den)
        return g > 1 ? RationalRate(num: num / g, den: den / g) : self
    }
    /// One frame as seconds, exactly.
    public var frameDuration: RationalTime { RationalTime(num: den, den: num) }
}

/// An exact, non-negative number of seconds as FCPXML writes it. Used to check
/// documents (contiguity, grid alignment); documents themselves carry strings.
public struct RationalTime: Equatable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public let num: Int64
    public let den: Int64
    /// Always stored reduced with a positive denominator, so `==` is value equality.
    public init(num: Int64, den: Int64) {
        precondition(den != 0, "RationalTime denominator must not be zero.")
        let sign: Int64 = den < 0 ? -1 : 1, g = Swift.max(FrameRate.gcd(num, den), 1)
        self.num = sign * num / g; self.den = sign * den / g
    }
    public static let zero = RationalTime(num: 0, den: 1)
    /// Parses `N/Ds`, `Ns` or `0s`, the forms FCPXML time attributes take.
    public init?(fcpxml text: String) {
        guard text.hasSuffix("s") else { return nil }
        let body = text.dropLast()
        let parts = body.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let n = Int64(parts[0]), let d = parts.count == 2 ? Int64(parts[1]) : 1, d > 0 else { return nil }
        self.init(num: n, den: d)
    }
    public var seconds: Double { Double(num) / Double(den) }
    /// Reduced form, for messages and tests only; documents use `FrameRate.timeString`.
    public var description: String { num == 0 ? "0s" : "\(num)/\(den)s" }
    /// The sum, or nil if it does not fit in `Int64` (only possible for hostile input).
    public func adding(_ other: RationalTime) -> RationalTime? {
        let g = FrameRate.gcd(den, other.den)
        let (a, o1) = num.multipliedReportingOverflow(by: other.den / g)
        let (b, o2) = other.num.multipliedReportingOverflow(by: den / g)
        let (sum, o3) = a.addingReportingOverflow(b)
        let (d, o4) = (den / g).multipliedReportingOverflow(by: other.den)
        return o1 || o2 || o3 || o4 ? nil : RationalTime(num: sum, den: d)
    }
    public static func < (a: Self, b: Self) -> Bool {
        a.num.multipliedFullWidth(by: b.den) < b.num.multipliedFullWidth(by: a.den)
    }
    /// True when this time is a whole number of `step`s, e.g. frames of a format.
    public func isMultiple(of step: RationalTime) -> Bool {
        // (num/den) ÷ (step.num/step.den) is whole when den·step.num divides num·step.den.
        guard step.num > 0 else { return false }
        let (divisor, o1) = den.multipliedReportingOverflow(by: step.num)
        let (dividend, o2) = num.multipliedReportingOverflow(by: step.den)
        return !o1 && !o2 && dividend % divisor == 0
    }
}

/// Frame-rate arithmetic for the Final Cut handoff (CUTTING_ROOM_PLAN.md §3.2, §3.3,
/// §7.2), ported from FirstCutPro's `fcpxml.py`. Everything is integer arithmetic on
/// `Int64`: a 4-hour clip at 120 fps in microseconds times 120000 stays below 2^63.
public enum FrameRate {
    /// AVFoundation's `nominalFrameRate` is a `Float`; NTSC rates must become their exact
    /// 1001 rationals or every time in the document drifts off Final Cut's grid.
    static let ntsc: [(nominal: Double, rate: RationalRate)] = [
        (23.976, RationalRate(num: 24_000, den: 1_001)), (29.97, RationalRate(num: 30_000, den: 1_001)),
        (47.952, RationalRate(num: 48_000, den: 1_001)), (59.94, RationalRate(num: 60_000, den: 1_001)),
        (119.88, RationalRate(num: 120_000, den: 1_001)),
    ]
    static let tolerance = 0.001

    /// Maps a probed rate to an exact rational: the NTSC pairs and whole-number rates
    /// within 0.001, else the exact decimal (`12.5` → 25/2), like Python's
    /// `Fraction(str(rate))`. A decimal whose exact form would not fit `RationalRate`
    /// (float noise such as 14.98500061) is rounded to three places first. A rate that
    /// is not finite and positive returns 0/1, which `RationalRate.validate` rejects.
    public static func snap(_ nominal: Double) -> RationalRate {
        guard nominal.isFinite, nominal > 0, nominal <= 1_000_000 else { return RationalRate(num: 0, den: 1) }
        if let match = ntsc.first(where: { abs(nominal - $0.nominal) < tolerance }) { return match.rate }
        let whole = nominal.rounded()
        if whole >= 1, abs(nominal - whole) < tolerance { return RationalRate(num: Int64(whole), den: 1) }
        if let exact = decimal("\(nominal)"), exact.num <= 1_000_000, exact.den <= 1_000_000 { return exact }
        return RationalRate(num: Int64((nominal * 1000).rounded()), den: 1000).reduced
    }

    static func decimal(_ text: String) -> RationalRate? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), !parts[0].isEmpty, parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let whole = Int64(parts[0]) else { return nil }
        let fraction = parts.count == 2 ? String(parts[1].reversed().drop { $0 == "0" }.reversed()) : ""
        guard fraction.count <= 15 else { return nil }
        var den: Int64 = 1
        for _ in 0..<fraction.count { den *= 10 }
        guard let fractionValue = fraction.isEmpty ? 0 : Int64(fraction) else { return nil }
        let (scaled, overflow) = whole.multipliedReportingOverflow(by: den)
        guard !overflow, scaled <= Int64.max - fractionValue else { return nil }
        return RationalRate(num: scaled + fractionValue, den: den).reduced
    }

    // MARK: Frame grid

    /// Frames at `rate` that fit in `us` microseconds, rounded down: the only way a
    /// transcript time becomes a Final Cut time (`_floor_frames`). Negative times floor
    /// towards minus infinity.
    public static func floorFrames(us: Int64, rate: RationalRate) -> Int64 {
        mulDivFloor(us, rate.num, 1_000_000 * rate.den)
    }

    /// `"\(frames × den)/\(num)s"` from the reduced rate, never reduced further, and `"0s"`
    /// for zero (`_time_from_frames`): 60 frames at 29.97 is `60060/30000s`, one frame at
    /// 30 is `1/30s`. Final Cut reads the denominator as the grid, so it must stay the rate's.
    public static func timeString(frames: Int64, rate: RationalRate) -> String {
        guard frames != 0 else { return "0s" }
        let r = rate.reduced
        return "\(frames * r.den)/\(r.num)s"
    }

    /// A format's `frameDuration`: one frame, e.g. `1001/30000s`.
    public static func frameDurationString(_ rate: RationalRate) -> String { timeString(frames: 1, rate: rate) }

    /// The FCPXML time-attribute grammar (`test_fcpxml.py:18`).
    public static let timeStringPattern = "^(?:\\d+/\\d+s|0s)$"
    public static func isTimeString(_ text: String) -> Bool {
        text.range(of: timeStringPattern, options: .regularExpression) != nil
    }

    /// Converts a whole number of source frames to whole sequence frames, rounding down,
    /// as `_plan_segments` does: `sourceFrames × sourceFrameDuration` floored on the
    /// sequence grid. 119 frames at 23.976 is 148 frames at 29.97 (148.75 floored).
    public static func sequenceFrames(sourceFrames: Int64, source: RationalRate, sequence: RationalRate) -> Int64 {
        mulDivFloor(sourceFrames, source.den * sequence.num, source.num * sequence.den)
    }

    // MARK: Timecode

    /// Parses an embedded SMPTE start timecode (`HH:MM:SS:FF`, or with `;` for drop-frame)
    /// into real frames at `rate`, a port of FirstCutPro's `_timecode_start`
    /// (`scenes.py:1282-1311`). Frames count at the nominal rate (29.97 counts as 30);
    /// drop-frame numbering removes `round(nominal × 2 / 30)` labels per minute except
    /// every tenth. `22:08:03:00` at 30 is 2 390 490 frames (79683 s); `00:01:00;02` at
    /// 30000/1001 is 1800 frames (3003/50 s). Nil when the text is not a valid timecode.
    public static func parseTimecode(_ text: String, rate: RationalRate) -> TimecodeStart? {
        guard rate.num > 0, rate.den > 0 else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let dropFrame = trimmed.contains(";")
        let parts = trimmed.replacingOccurrences(of: ";", with: ":").split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var values: [Int64] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 9, part.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int64(part) else { return nil }
            values.append(value)
        }
        let (hours, minutes, seconds, frames) = (values[0], values[1], values[2], values[3])
        // Python's round() is round-half-even; match it so 12.5 fps counts as 12.
        let nominal = Int64(rate.fps.rounded(.toNearestOrEven))
        guard nominal > 0, minutes < 60, seconds < 60, frames < nominal, hours < 1_000 else { return nil }
        let totalMinutes = hours * 60 + minutes
        var frameNumber = (hours * 3600 + minutes * 60 + seconds) * nominal + frames
        if dropFrame {
            let droppedPerMinute = Int64((Double(nominal) * 2 / 30).rounded(.toNearestOrEven))
            frameNumber -= droppedPerMinute * (totalMinutes - totalMinutes / 10)
        }
        guard frameNumber >= 0 else { return nil }
        return TimecodeStart(frames: frameNumber, dropFrame: dropFrame)
    }

    // MARK: Formats

    /// Final Cut's named sizes (`fcpxml.py:19-26`).
    static let standardSizes: [String: String] = [
        "1280x720": "720", "1920x1080": "1080", "2048x1080": "2K",
        "3840x2160": "3840x2160", "4096x2160": "4096x2160", "7680x4320": "7680x4320",
    ]
    /// Final Cut's rate suffixes, keyed by the reduced rate (`fcpxml.py:28-42`).
    static let standardRates: [RationalRate: String] = [
        RationalRate(num: 24_000, den: 1_001): "2398", RationalRate(num: 24, den: 1): "24", RationalRate(num: 25, den: 1): "25",
        RationalRate(num: 30_000, den: 1_001): "2997", RationalRate(num: 30, den: 1): "30",
        RationalRate(num: 48_000, den: 1_001): "4795", RationalRate(num: 48, den: 1): "48", RationalRate(num: 50, den: 1): "50",
        RationalRate(num: 60_000, den: 1_001): "5994", RationalRate(num: 60, den: 1): "60", RationalRate(num: 100, den: 1): "100",
        RationalRate(num: 120_000, den: 1_001): "11988", RationalRate(num: 120, den: 1): "120",
    ]

    /// `FFVideoFormat1080p2997` and friends, or nil for a size or rate Final Cut has no
    /// preset for. A format without a name is fine for an asset but not for a sequence.
    public static func standardFormatName(width: Int, height: Int, rate: RationalRate) -> String? {
        guard let size = standardSizes["\(width)x\(height)"], let suffix = standardRates[rate.reduced] else { return nil }
        return "FFVideoFormat\(size)p\(suffix)"
    }

    /// Largest first, the 16:9 presets a non-standard master is projected onto. DCI 2K and
    /// 4K are not 16:9, and Final Cut refuses the 2K sequence name, so they are never chosen.
    static let sequenceSizeCandidates: [(width: Int, height: Int)] = [
        (7680, 4320), (3840, 2160), (1920, 1080), (1280, 720),
    ]

    /// The preset rate a clip is placed at. Phones record a variable rate and report its
    /// average (29.991 for 29.97): a variable clip goes on the NTSC rate within 1% of it, else
    /// the nearest preset. A constant rate keeps itself unless it is within 1% of a preset.
    public static func placementRate(_ rate: RationalRate, variable: Bool) -> RationalRate {
        let rate = rate.reduced
        guard rate.fps > 0, standardRates[rate] == nil else { return rate }
        let close = standardRates.keys.filter { abs($0.fps - rate.fps) <= $0.fps * 0.01 }
        if let match = close.first(where: { $0.den == 1001 }) ?? close.first { return match }
        return variable ? nearestStandardRate(rate) : rate
    }

    /// The Final Cut preset rate closest to `rate`; a tie keeps the lower rate.
    public static func nearestStandardRate(_ rate: RationalRate) -> RationalRate {
        standardRates.keys.min { a, b in
            let da = abs(a.fps - rate.fps), db = abs(b.fps - rate.fps)
            return da != db ? da < db : a.fps < b.fps
        } ?? rate
    }

    /// The size of the sequence format for a first spine clip of this size and rate
    /// (`_sequence_format_key`, the square-master fix in FirstCutPro's CHANGELOG). A clip
    /// with a standard name keeps its own size; otherwise the largest standard 16:9 size
    /// whose width fits the clip's long edge, so 3840×3840 becomes 3840×2160; failing
    /// that the smallest standard size; and at a rate with no presets, the clip's own.
    /// Final Cut warns "Encountered an unexpected value" on an unnamed sequence format.
    public static func sequenceFormat(width: Int, height: Int, rate: RationalRate) -> (width: Int, height: Int) {
        if standardFormatName(width: width, height: height, rate: rate) != nil { return (width, height) }
        let longEdge = max(width, height)
        if let fit = sequenceSizeCandidates.first(where: { $0.width <= longEdge && standardFormatName(width: $0.width, height: $0.height, rate: rate) != nil }) {
            return fit
        }
        if let smallest = sequenceSizeCandidates.reversed().first(where: { standardFormatName(width: $0.width, height: $0.height, rate: rate) != nil }) {
            return smallest
        }
        return (width, height)
    }

    /// Final Cut's `audioRate` labels. Nil for a rate it has no label for; the attribute
    /// is then left out rather than written with a value that disagrees with the file.
    public static func audioRateLabel(hz: Int) -> String? {
        switch hz {
        case 32_000: "32k"
        case 44_100: "44.1k"
        case 48_000: "48k"
        case 88_200: "88.2k"
        case 96_000: "96k"
        case 176_400: "176.4k"
        case 192_000: "192k"
        default: nil
        }
    }
    public static let audioRateLabels: Set<String> = ["32k", "44.1k", "48k", "88.2k", "96k", "176.4k", "192k"]

    // MARK: Integer helpers

    static func gcd(_ a: Int64, _ b: Int64) -> Int64 {
        var (x, y) = (a.magnitude, b.magnitude)
        while y != 0 { (x, y) = (y, x % y) }
        return Int64(x)
    }
    /// `⌊a × b ÷ c⌋` with a 128-bit intermediate, so the product never traps; `c > 0`,
    /// and the quotient must fit (it always does for times on a frame grid).
    static func mulDivFloor(_ a: Int64, _ b: Int64, _ c: Int64) -> Int64 {
        let product = a.multipliedFullWidth(by: b)
        let (q, r) = c.dividingFullWidth(product)
        return r != 0 && (r < 0) != (c < 0) ? q - 1 : q
    }
}
