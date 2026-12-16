import Foundation

// Which camera's clock the shoot trusts, and how far every other camera's clock is from it.
// Ported from FirstCutPro (`engine/firstcut_engine/analysis.py`: `reference_camera`,
// `suggest_camera_offset`, `reconcile_timezones`). Simon's iPhone 17 Pro Max is always with
// him and always in the right zone, so it is the reference; an action camera still set to
// home time is found out by sliding its clips in 30-minute steps until they land among the
// reference camera's. Unlike FirstCutPro, a qualifying offset is applied at once (Simon wants
// it worked out), except on a camera whose own clips carry a zone, where it stays a
// suggestion. Pure: `ShootStory.refresh` runs it and stores the result in the shoot.

/// How far one camera's clock is from the reference camera's.
public struct CameraClockOffset: Codable, Equatable, Hashable, Sendable {
    public enum Status: String, Codable, CaseIterable, Sendable {
        /// Found, not applied: the camera's clips carry their own zone, so their times are
        /// probably right already. Apply pins it.
        case suggested
        /// Found and applied automatically; worked out again whenever the clips change.
        case applied
        /// You said no; kept as it is until you reset it.
        case dismissed
        /// You set or confirmed it; kept as it is until you reset it.
        case manual
    }
    /// Added to the camera's times to put them on the reference clock.
    public var minutes: Int
    public var status: Status
    /// Clips that landed within 45 minutes of a reference clip at this offset; nil when set by hand.
    public var score: Int?
    public init(minutes: Int, status: Status, score: Int? = nil) { self.minutes = minutes; self.status = status; self.score = score }
    /// The camera's times are shifted by it.
    public var isApplied: Bool { status == .applied || status == .manual }
    /// A rerun leaves it alone.
    public var isYours: Bool { status == .dismissed || status == .manual }
}

public enum ShootClock {
    /// FirstCutPro's `OFFSET_MINUTES_MIN/MAX`, `OFFSET_STEP_MINUTES` and `OFFSET_MATCH_MINUTES`.
    public static let offsetRangeMinutes = -14 * 60...14 * 60
    public static let stepMinutes = 30
    public static let matchMinutes = 45
    /// A camera needs this many timed clips before an offset is suggested.
    public static let minimumClips = 3
    /// The furthest a hand-set offset may go.
    public static let manualLimitMinutes = 24 * 60

    /// `iPhone17P`, `iPhone 17 Pro Max`, `IPHONE17`: the camera that is always on the true clock.
    public static func isTrueClockName(_ name: String) -> Bool {
        name.range(of: "iphone ?17", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The trusted clock: your choice when it names a camera of the shoot; else the camera named
    /// like the iPhone 17 (the one with most clips if several); else the camera with the most
    /// clips whose capture time carries a zone, then the most clips, then by name
    /// (`reference_camera`, with zones standing in for GPS). Nil for a shoot without cameras.
    public static func referenceCamera(_ shoot: Shoot) -> String? {
        if let chosen = shoot.referenceCameraId, shoot.camera(chosen) != nil { return chosen }
        struct Count { var id: String; var name: String; var clips = 0; var zoned = 0; var named = false }
        var counts: [String: Count] = [:]
        for camera in shoot.cameras { counts[camera.id] = Count(id: camera.id, name: camera.name, named: isTrueClockName(camera.name)) }
        for clip in shoot.clips {
            counts[clip.cameraId, default: Count(id: clip.cameraId, name: clip.cameraId)].clips += 1
            if clip.source?.captureTimeSource?.hasZone == true, clip.source?.capturedAt != nil { counts[clip.cameraId]!.zoned += 1 }
        }
        return counts.values.min { a, b in
            if a.named != b.named { return a.named }
            if !a.named, a.zoned != b.zoned { return a.zoned > b.zoned }
            if a.clips != b.clips { return a.clips > b.clips }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }?.id
    }

    // MARK: Suggesting an offset

    /// Camera times that land within `matchMinutes` of some reference time after `offset` minutes.
    static func score(_ offset: Int, reference: [TimeInterval], camera: [TimeInterval]) -> Int {
        let shift = Double(offset * 60), limit = Double(matchMinutes * 60)
        return camera.reduce(0) { $0 + (nearest(to: $1 + shift, in: reference) <= limit ? 1 : 0) }
    }

    /// Summed distance from each shifted camera time to its nearest reference time.
    static func distance(_ offset: Int, reference: [TimeInterval], camera: [TimeInterval]) -> Double {
        let shift = Double(offset * 60)
        return camera.reduce(0) { $0 + nearest(to: $1 + shift, in: reference) }
    }

    /// Distance to the nearest value of the sorted `values`.
    static func nearest(to value: TimeInterval, in values: [TimeInterval]) -> TimeInterval {
        var low = 0, high = values.count
        while low < high {
            let mid = (low + high) / 2
            if values[mid] < value { low = mid + 1 } else { high = mid }
        }
        var best = TimeInterval.infinity
        if low < values.count { best = min(best, abs(values[low] - value)) }
        if low > 0 { best = min(best, abs(values[low - 1] - value)) }
        return best
    }

    /// FirstCutPro's `suggest_camera_offset`: every 30-minute offset from −14 h to +14 h is
    /// scored by how many of the camera's clips land within 45 minutes of a reference clip. The
    /// best (ties: smaller total distance, then smaller |offset|, then the more negative) is
    /// suggested when it is not zero and scores at least max(3, 1.5 × the score at zero). The
    /// camera needs at least three timed clips, the reference at least one.
    public static func suggestOffset(reference: [Date], camera: [Date]) -> (minutes: Int, score: Int)? {
        let reference = reference.map(\.timeIntervalSinceReferenceDate).sorted()
        let camera = camera.map(\.timeIntervalSinceReferenceDate)
        guard camera.count >= minimumClips, !reference.isEmpty else { return nil }
        let offsets = Array(stride(from: offsetRangeMinutes.lowerBound, through: offsetRangeMinutes.upperBound, by: stepMinutes))
        let scores = offsets.map { score($0, reference: reference, camera: camera) }
        var best = 0
        var bestDistance = distance(offsets[0], reference: reference, camera: camera)
        for index in offsets.indices.dropFirst() {
            let d = distance(offsets[index], reference: reference, camera: camera)
            let (a, b) = (offsets[index], offsets[best])
            let better = scores[index] != scores[best] ? scores[index] > scores[best]
                : d != bestDistance ? d < bestDistance
                : abs(a) != abs(b) ? abs(a) < abs(b)
                : a < b
            if better { best = index; bestDistance = d }
        }
        let bestScore = scores[best], zeroScore = score(0, reference: reference, camera: camera)
        guard offsets[best] != 0, Double(bestScore) >= max(3, 1.5 * Double(zeroScore)) else { return nil }
        return (offsets[best], bestScore)
    }

    // MARK: The shoot

    /// Each clip's camera-clock time, grouped by camera.
    static func rawTimes(_ shoot: Shoot) -> [String: [Date]] {
        var times: [String: [Date]] = [:]
        for clip in shoot.clips { if let time = clip.rawCaptureTime { times[clip.cameraId, default: []].append(time) } }
        return times
    }

    /// Most of the camera's timed clips carry a zone the camera reported.
    static func carriesZones(_ cameraId: String, in shoot: Shoot) -> Bool {
        let timed = shoot.clips.filter { $0.cameraId == cameraId && $0.rawCaptureTime != nil }
        let zoned = timed.filter { $0.source?.capturedAt != nil && $0.source?.captureTimeSource?.hasZone == true }
        return !timed.isEmpty && zoned.count * 2 > timed.count
    }

    /// FirstCutPro's `reconcile_timezones`: an offset for every camera but the reference, and
    /// each clip's corrected capture time. Offsets you dismissed or set are kept as they are;
    /// the rest are worked out again, applied at once unless the camera carries its own zones.
    /// Returns whether the shoot changed.
    @discardableResult
    public static func reconcile(_ shoot: inout Shoot) -> Bool {
        let before = (shoot.clockOffsets, shoot.clips.map(\.correctedCaptureAt))
        let reference = referenceCamera(shoot)
        let times = rawTimes(shoot)
        let existing = shoot.clockOffsets ?? [:]
        var next: [String: CameraClockOffset] = [:]
        for camera in shoot.cameras where camera.id != reference {
            if let kept = existing[camera.id], kept.isYours { next[camera.id] = kept; continue }
            guard let reference, let suggestion = suggestOffset(reference: times[reference] ?? [], camera: times[camera.id] ?? []) else { continue }
            next[camera.id] = CameraClockOffset(minutes: suggestion.minutes, status: carriesZones(camera.id, in: shoot) ? .suggested : .applied,
                                                score: suggestion.score)
        }
        shoot.clockOffsets = next.isEmpty && shoot.clockOffsets == nil ? nil : next
        for index in shoot.clips.indices {
            shoot.clips[index].correctedCaptureAt = corrected(shoot.clips[index], offsets: next)
        }
        return before.0 != shoot.clockOffsets || before.1 != shoot.clips.map(\.correctedCaptureAt)
    }

    static func corrected(_ clip: ShootClip, offsets: [String: CameraClockOffset]) -> Date? {
        guard let offset = offsets[clip.cameraId], offset.isApplied, offset.minutes != 0, let raw = clip.rawCaptureTime else { return nil }
        return raw.addingTimeInterval(TimeInterval(offset.minutes * 60))
    }

    /// A camera as the Clocks control shows it.
    public struct CameraState: Equatable, Sendable, Identifiable {
        public var id: String { cameraId }
        public var cameraId: String
        public var name: String
        public var isReference: Bool
        public var offset: CameraClockOffset?
        /// No offset was found and at least half of its (three or more) clips already land among
        /// the reference camera's.
        public var inSync: Bool
        /// Clips with any capture time, and those whose time carries a zone.
        public var timedClips: Int
        public var zonedClips: Int
    }

    /// Every camera of the shoot, the reference first, then in the shoot's camera order.
    public static func states(_ shoot: Shoot) -> [CameraState] {
        let reference = referenceCamera(shoot)
        let times = rawTimes(shoot)
        let referenceTimes = (reference.flatMap { times[$0] } ?? []).map(\.timeIntervalSinceReferenceDate).sorted()
        let cameras = shoot.cameras.sorted { ($0.id == reference ? 0 : 1, $0.sortOrder, $0.name) < ($1.id == reference ? 0 : 1, $1.sortOrder, $1.name) }
        return cameras.map { camera in
            let own = (times[camera.id] ?? []).map(\.timeIntervalSinceReferenceDate)
            let zoned = shoot.clips.filter { $0.cameraId == camera.id && $0.source?.capturedAt != nil && $0.source?.captureTimeSource?.hasZone == true }.count
            let atZero = referenceTimes.isEmpty ? 0 : score(0, reference: referenceTimes, camera: own)
            let offset = camera.id == reference ? nil : shoot.clockOffsets?[camera.id]
            return CameraState(cameraId: camera.id, name: camera.name, isReference: camera.id == reference, offset: offset,
                               inSync: camera.id != reference && offset == nil && own.count >= minimumClips && atZero * 2 >= own.count,
                               timedClips: own.count, zonedClips: zoned)
        }
    }

    /// Whether the clip's time can be trusted as it stands: the reference camera's, a camera
    /// with an applied offset or already in sync, or a time the camera gave its zone for.
    public static func trustedCameras(_ shoot: Shoot) -> Set<String> {
        Set(states(shoot).filter { $0.isReference || $0.inSync || $0.offset?.isApplied == true }.map(\.cameraId))
    }

    // MARK: Zones, for showing times
}
