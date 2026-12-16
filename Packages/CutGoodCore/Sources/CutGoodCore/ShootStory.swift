import Foundation

// What kind of video the footage is, and the few phases it falls into: the organisation Simon
// sees in the Clips tab, the rough cut's segments and Final Cut's keyword list. A flight video
// gets five fixed phases, placed by the time each clip was filmed on the true clock
// (`ShootClock`) with the pictures' trip stage as evidence; anything else gets sessions split
// at long gaps, named after what the pictures show. Pure: the Mac runs `refresh` whenever the
// pictures, the clips' times, the offsets or the reference camera change, and stores the
// result on each clip.

/// What the footage is, worked out from all of its clips.
public enum ShootStoryKind: String, Codable, CaseIterable, Sendable {
    case flight, other
}

/// The five phases of a flight video, in order.
public enum FlightPhase: Int, Codable, CaseIterable, Identifiable, Sendable, Comparable {
    case preBoarding = 1, boarding, earlyFlight, lateFlight, arrival
    public var id: Int { rawValue }
    public var label: String {
        switch self {
        case .preBoarding: "Pre-boarding"
        case .boarding: "Boarding"
        case .earlyFlight: "Early flight"
        case .lateFlight: "Late flight"
        case .arrival: "Arrival"
        }
    }
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// Where a trip stage belongs when time says nothing. Nil for `other`.
    public init?(stage: TripStage) {
        switch stage {
        case .beforeAirport, .checkIn, .security, .lounge, .gate: self = .preBoarding
        case .boarding: self = .boarding
        case .taxiTakeoff, .cruise, .mealService: self = .earlyFlight
        case .descentLanding: self = .lateFlight
        case .arrival, .destination: self = .arrival
        case .other: return nil
        }
    }

    /// The phases a clip of this stage can plausibly be filmed in: a gate clip may be timed in
    /// the boarding window, a cruise clip in either half of the flight.
    public static func compatible(with stage: TripStage) -> Set<FlightPhase> {
        switch stage {
        case .beforeAirport, .checkIn, .security, .lounge, .gate: [.preBoarding, .boarding]
        case .boarding: [.preBoarding, .boarding, .earlyFlight]
        case .taxiTakeoff: [.boarding, .earlyFlight, .lateFlight]
        case .cruise, .mealService: [.earlyFlight, .lateFlight]
        case .descentLanding: [.earlyFlight, .lateFlight, .arrival]
        case .arrival, .destination: [.lateFlight, .arrival]
        case .other: Set(allCases)
        }
    }
}

/// A clip's place in the story.
public struct StoryPlacement: Equatable, Sendable {
    public var phase: String
    /// 1-based.
    public var order: Int
    public init(phase: String, order: Int) { self.phase = phase; self.order = order }
}

public enum ShootStory {
    /// The stages that are filmed on board.
    public static let flightStages: Set<TripStage> = [.boarding, .taxiTakeoff, .cruise, .mealService, .descentLanding]
    /// Clips further apart than this start a new cluster (flight anchors) or session (other videos).
    public static let clusterGap: TimeInterval = 45 * 60
    public static let sessionGap: TimeInterval = 45 * 60
    /// Other videos keep at most this many sessions: the smallest are merged into a neighbour.
    public static let sessionLimit = 8
    public static let untitledSession = "Session"

    // MARK: Kind

    /// Words in what the pictures show that put the clip inside an aircraft cabin.
    static let cabinPattern = #"\b(cabin|in-?flight|onboard|on board|aboard|window seat|seat ?back|seatback|aisle|galley|flight attendants?|cabin crew|tray table|overhead (bin|locker)s?|cockpit|business class|economy class|premium economy|lie-?flat|seat pitch|wing view|airline meal|mid-?flight)\b"#

    /// The clip's pictures say it was filmed on board.
    public static func showsCabin(_ vision: ClipVision) -> Bool {
        let text = ([vision.description, vision.segment, vision.notes] + vision.tags).joined(separator: " ")
        return text.range(of: cabinPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A flight video when at least two clips the pictures placed on board (a flight stage, or
    /// a description of the cabin) make up five clips or a quarter of the clips the pictures
    /// were looked at; else a trip.
    public static func kind(_ shoot: Shoot) -> ShootStoryKind {
        let seen = shoot.clips.compactMap(\.vision)
        let staged = seen.filter { $0.stage != nil }.count
        let aboard = seen.filter { vision in vision.stage.map(flightStages.contains) == true || showsCabin(vision) }.count
        let base = max(staged, 1)
        return aboard >= 2 && (aboard >= 5 || aboard * 4 >= base) ? .flight : .other
    }

    // MARK: Refresh

    /// Offsets and corrected times (`ShootClock.reconcile`), then every clip's phase. Nothing is
    /// placed until the pictures of at least one clip were looked at. Returns whether it changed.
    @discardableResult
    public static func refresh(_ shoot: inout Shoot) -> Bool {
        let before = shoot.clips.map { [$0.phase ?? "", "\($0.phaseOrder ?? 0)"] }
        let clocks = ShootClock.reconcile(&shoot)
        let placements = placements(shoot)
        for index in shoot.clips.indices {
            let placement = placements[shoot.clips[index].id]
            shoot.clips[index].phase = placement?.phase
            shoot.clips[index].phaseOrder = placement?.order
        }
        return clocks || before != shoot.clips.map { [$0.phase ?? "", "\($0.phaseOrder ?? 0)"] }
    }

    public static func refreshed(_ shoot: Shoot) -> Shoot {
        var copy = shoot
        refresh(&copy)
        return copy
    }

    /// Each clip's phase, from the shoot's corrected times as they stand.
    public static func placements(_ shoot: Shoot) -> [String: StoryPlacement] {
        guard shoot.clips.contains(where: { $0.vision != nil }) else { return [:] }
        switch kind(shoot) {
        case .flight:
            return flightPhases(shoot).mapValues { StoryPlacement(phase: $0.label, order: $0.rawValue) }
        case .other:
            return sessions(shoot)
        }
    }

    // MARK: Flight

    /// The moments the flight phases turn over.
    public struct FlightAnchors: Equatable, Sendable {
        /// The first cluster of boarding clips.
        public var boarding: Date?
        /// The first cluster of taxi, takeoff, cruise or meal clips after boarding.
        public var departure: Date?
        /// The first cluster of arrival clips after departure, else just after the last clip
        /// filmed on board.
        public var landing: Date?
        /// Halfway between departure and landing: early flight before, late flight after.
        public var midFlight: Date? {
            guard let departure, let landing, landing > departure else { return nil }
            return departure.addingTimeInterval(landing.timeIntervalSince(departure) / 2)
        }

        /// The phase a time alone falls in; nil when there are no anchors at all.
        public func phase(at time: Date) -> FlightPhase? {
            if let landing, time >= landing { return .arrival }
            if let departure, time >= departure {
                if let midFlight { return time < midFlight ? .earlyFlight : .lateFlight }
                return .earlyFlight
            }
            if let boarding, time >= boarding { return .boarding }
            return boarding == nil && departure == nil && landing == nil ? nil : .preBoarding
        }
    }

    struct Item { var id: String; var time: Date?; var stage: TripStage?; var trusted: Bool }

    static func items(_ shoot: Shoot) -> [Item] {
        let trusted = ShootClock.trustedCameras(shoot)
        return shoot.clips.map { clip in
            Item(id: clip.id, time: clip.captureTime, stage: clip.vision?.stage,
                 trusted: trusted.contains(clip.cameraId) || (clip.source?.captureTimeSource?.hasZone == true && clip.source?.capturedAt != nil))
        }
    }

    /// The start of the first cluster (clips no more than 45 minutes apart) of clips at these
    /// stages from `after` on, needing two clips when there are two: a lone mistimed clip does
    /// not move an anchor. Clips on a trusted clock are used when there are any.
    static func anchor(_ items: [Item], stages: Set<TripStage>, after: Date?) -> Date? {
        let all = items.filter { item in
            guard let stage = item.stage, stages.contains(stage), let time = item.time else { return false }
            return after.map { time >= $0 } ?? true
        }
        let trusted = all.filter(\.trusted)
        let times = (trusted.isEmpty ? all : trusted).compactMap(\.time).sorted()
        guard let first = times.first else { return nil }
        let need = times.count >= 2 ? 2 : 1
        var start = first, count = 0, previous = first
        for time in times {
            if time.timeIntervalSince(previous) > clusterGap { start = time; count = 0 }
            count += 1; previous = time
            if count >= need { return start }
        }
        return first
    }

    static func flightAnchors(_ items: [Item]) -> FlightAnchors {
        var anchors = FlightAnchors()
        anchors.boarding = anchor(items, stages: [.boarding], after: nil)
        anchors.departure = anchor(items, stages: [.taxiTakeoff, .cruise, .mealService], after: anchors.boarding)
        if let after = anchors.departure ?? anchors.boarding {
            anchors.landing = anchor(items, stages: [.arrival, .destination], after: after)
            if anchors.landing == nil, anchors.departure != nil {
                // No arrival clips: the flight ends with the last clip filmed on board.
                let aboard = items.filter { item in
                    guard let stage = item.stage, let time = item.time else { return false }
                    return [.taxiTakeoff, .cruise, .mealService, .descentLanding].contains(stage) && time >= after
                }
                let pool = aboard.contains(where: \.trusted) ? aboard.filter(\.trusted) : aboard
                anchors.landing = pool.compactMap(\.time).max()?.addingTimeInterval(1)
            }
        }
        return anchors
    }

    /// Every clip's flight phase. A timed clip takes the phase its time falls in, unless its
    /// trip stage cannot be filmed then (a cabin shot timed before boarding, on a camera whose
    /// clock is off): then the nearest phase the stage allows, or the stage's own phase when
    /// that is further than one phase away. A clip without a time takes its stage's phase.
    public static func flightPhases(_ shoot: Shoot) -> [String: FlightPhase] {
        let items = items(shoot)
        let anchors = flightAnchors(items)
        var result: [String: FlightPhase] = [:]
        for item in items {
            let byStage = item.stage.flatMap(FlightPhase.init(stage:))
            guard let time = item.time, let byTime = anchors.phase(at: time) else {
                if let byStage { result[item.id] = byStage }
                continue
            }
            guard let stage = item.stage, stage != .other else { result[item.id] = byTime; continue }
            let allowed = FlightPhase.compatible(with: stage)
            if allowed.contains(byTime) { result[item.id] = byTime; continue }
            let nearest = allowed.min { a, b in
                let da = abs(a.rawValue - byTime.rawValue), db = abs(b.rawValue - byTime.rawValue)
                return da != db ? da < db : a == byStage
            }!
            result[item.id] = abs(nearest.rawValue - byTime.rawValue) <= 1 ? nearest : (byStage ?? nearest)
        }
        return result
    }

    // MARK: Other videos

    /// Sessions of clips split at gaps over 45 minutes between one clip's end and the next
    /// clip's start (on the corrected clock), each named after the segment the pictures give most
    /// of its clips; neighbours with the same name are joined, and past eight sessions the
    /// smallest is merged into its nearer neighbour. A clip without a time joins the session
    /// named after its segment, if there is one.
    public static func sessions(_ shoot: Shoot) -> [String: StoryPlacement] {
        let timed = shoot.clips.enumerated().filter { $0.element.captureTime != nil }.sorted { a, b in
            let x = a.element.captureOrderKey, y = b.element.captureOrderKey
            return x < y ? true : y < x ? false : a.offset < b.offset
        }.map(\.element)
        struct Session { var clips: [ShootClip]; var start: Date; var end: Date }
        var sessions: [Session] = []
        for clip in timed {
            let start = clip.captureTime!, end = start.addingTimeInterval(Double(clip.durationUs ?? 0) / 1_000_000)
            if let last = sessions.last, start.timeIntervalSince(last.end) <= sessionGap {
                sessions[sessions.count - 1].clips.append(clip)
                sessions[sessions.count - 1].end = max(last.end, end)
            } else {
                sessions.append(Session(clips: [clip], start: start, end: end))
            }
        }
        func title(_ clips: [ShootClip]) -> String? {
            var counts: [String: (label: String, count: Int, first: Int)] = [:]
            for (index, clip) in clips.enumerated() {
                guard let label = clip.vision?.segment.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { continue }
                let key = label.lowercased()
                if let entry = counts[key] { counts[key] = (entry.label, entry.count + 1, entry.first) } else { counts[key] = (String(label.prefix(60)), 1, index) }
            }
            return counts.values.min { $0.count != $1.count ? $0.count > $1.count : $0.first < $1.first }?.label
        }
        func merge(_ index: Int, into other: Int) {
            let (a, b) = (min(index, other), max(index, other))
            sessions[a].clips += sessions[b].clips
            sessions[a].end = max(sessions[a].end, sessions[b].end)
            sessions.remove(at: b)
        }
        // Neighbours the pictures name alike are one session.
        var index = 1
        while index < sessions.count {
            if let a = title(sessions[index - 1].clips), let b = title(sessions[index].clips), a.lowercased() == b.lowercased() {
                merge(index, into: index - 1)
            } else { index += 1 }
        }
        while sessions.count > sessionLimit {
            let smallest = sessions.indices.min { a, b in
                let ca = sessions[a].clips.count, cb = sessions[b].clips.count
                return ca != cb ? ca < cb : a < b
            }!
            let gapBefore = smallest > 0 ? sessions[smallest].start.timeIntervalSince(sessions[smallest - 1].end) : .infinity
            let gapAfter = smallest < sessions.count - 1 ? sessions[smallest + 1].start.timeIntervalSince(sessions[smallest].end) : .infinity
            merge(smallest, into: gapBefore <= gapAfter ? smallest - 1 : smallest + 1)
        }
        var result: [String: StoryPlacement] = [:]
        var byTitle: [String: StoryPlacement] = [:]
        for (offset, session) in sessions.enumerated() {
            let placement = StoryPlacement(phase: title(session.clips) ?? untitledSession, order: offset + 1)
            for clip in session.clips { result[clip.id] = placement }
            if byTitle[placement.phase.lowercased()] == nil { byTitle[placement.phase.lowercased()] = placement }
        }
        for clip in shoot.clips where clip.captureTime == nil {
            if let label = clip.vision?.segment.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), let placement = byTitle[label] {
                result[clip.id] = placement
            }
        }
        return result
    }

    // MARK: Outline
}
