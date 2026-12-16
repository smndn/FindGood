import Foundation

// The channel's shot length (docs/CHANNEL_IDENTITY_PLAN.md, "Channel guidelines"): found footage
// changes shot every few seconds instead of one clip sitting over a long beat. A guideline of the
// channel, kept on this Mac beside its brand kit, and applied, to a degree, where `Placement.plan`
// lays found footage over a voiceover. Made beats (maps, graphics, animations) are exempt, and so
// are the time-lapse bed and montages, which never go through the placement. Pure: no files are read
// here except by `ChannelGuidelinesStore`.

/// A channel guideline: how long a shot of found footage stays up before the next one. `minSeconds`…
/// `maxSeconds` is the quick speed's range, and the range of a beat with no speed (sheets from before
/// speeds); `steady` and `linger` are the other speeds' (`Beat.Speed`, `rule(for:)`).
public struct ShotLength: Codable, Equatable, Hashable, Sendable {
    public var on: Bool
    public var minSeconds: Double
    public var maxSeconds: Double
    public var steady: Range
    public var linger: Range

    /// A speed's shortest and longest, in seconds.
    public struct Range: Codable, Equatable, Hashable, Sendable {
        public var minSeconds: Double
        public var maxSeconds: Double
        /// Kept within `ShotLength.limits`, the max never under the min.
        public init(_ minSeconds: Double, _ maxSeconds: Double) {
            self.minSeconds = ShotLength.clamp(minSeconds)
            self.maxSeconds = max(self.minSeconds, ShotLength.clamp(maxSeconds))
        }
        enum CodingKeys: String, CodingKey { case minSeconds, maxSeconds }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(try c.decode(Double.self, forKey: .minSeconds), try c.decode(Double.self, forKey: .maxSeconds))
        }
    }

    /// Flight Formula's, and a new channel's: change shots every 3–5 s; steady beats 5–8 s; a map, an
    /// animation or a great shot lingers 8–20 s.
    public static let standard = ShotLength(on: true, minSeconds: 3, maxSeconds: 5)
    public static let standardSteady = Range(5, 8)
    public static let standardLinger = Range(8, 20)
    /// What either end can be set to, in seconds.
    public static let limits: ClosedRange<Double> = 1...30

    static func clamp(_ value: Double) -> Double { value.isFinite ? min(max(value, limits.lowerBound), limits.upperBound) : limits.lowerBound }

    /// Kept within `limits`, the max never under the min.
    public init(on: Bool, minSeconds: Double, maxSeconds: Double, steady: Range = standardSteady, linger: Range = standardLinger) {
        self.on = on
        self.minSeconds = Self.clamp(minSeconds)
        self.maxSeconds = max(self.minSeconds, Self.clamp(maxSeconds))
        self.steady = steady
        self.linger = linger
    }

    enum CodingKeys: String, CodingKey { case on, minSeconds, maxSeconds, steady, linger }
    /// A file from before speeds takes the standard steady and linger ranges.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(on: try c.decodeIfPresent(Bool.self, forKey: .on) ?? true, minSeconds: try c.decodeIfPresent(Double.self, forKey: .minSeconds) ?? 3,
                  maxSeconds: try c.decodeIfPresent(Double.self, forKey: .maxSeconds) ?? 5,
                  steady: try c.decodeIfPresent(Range.self, forKey: .steady) ?? Self.standardSteady,
                  linger: try c.decodeIfPresent(Range.self, forKey: .linger) ?? Self.standardLinger)
    }

    public var minUs: Int64 { Int64((minSeconds * 1_000_000).rounded()) }
    public var maxUs: Int64 { Int64((maxSeconds * 1_000_000).rounded()) }

    /// A speed's range: quick (or none) is this rule's own.
    public func range(_ speed: Beat.Speed?) -> Range {
        switch speed {
        case .steady: steady
        case .linger: linger
        case .quick, nil: Range(minSeconds, maxSeconds)
        }
    }

    /// The rule a beat of `speed` is paced by: this one, with that speed's range.
    public func rule(for speed: Beat.Speed?) -> ShotLength {
        let range = range(speed)
        return ShotLength(on: on, minSeconds: range.minSeconds, maxSeconds: range.maxSeconds, steady: steady, linger: linger)
    }

    /// How long a made beat (a map, a graphic, an animation) wants to be up: its words' `spokenUs`, run
    /// on to its speed's shortest when that is longer, so a map gets time to play out after a short line.
    /// Never cut below its words. Off, or with no speed, just its words.
    public func madeUs(spokenUs: Int64, speed: Beat.Speed?) -> Int64 {
        guard on, let speed else { return spokenUs }
        return max(spokenUs, rule(for: speed).minUs)
    }

    public static func seconds(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }
}

/// What the editor chose about a beat's shots (`OverlayState.shots`).
public struct ShotChoice: Codable, Equatable, Sendable {
    /// One shot for this beat: the channel's shot length neither splits it nor merges it away.
    public var single: Bool
    /// Picks for its later shots, by shot number from 2 (`"2"`, `"3"`…): only clips. The first
    /// shot's pick is the beat's own (`OverlayState.picks`).
    public var picks: [String: OverlayPick]

    public init(single: Bool = false, picks: [String: OverlayPick] = [:]) { self.single = single; self.picks = picks }
    public var isEmpty: Bool { !single && picks.isEmpty }
    public func pick(shot: Int) -> OverlayPick? { picks[String(shot)] }

    enum CodingKeys: String, CodingKey { case single, picks }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        single = try c.decodeIfPresent(Bool.self, forKey: .single) ?? false
        picks = try c.decodeIfPresent([String: OverlayPick].self, forKey: .picks) ?? [:]
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if single { try c.encode(true, forKey: .single) }
        if !picks.isEmpty { try c.encode(picks, forKey: .picks) }
    }

    var isValid: Bool {
        picks.count <= 99 && picks.allSatisfy { key, pick in
            guard let shot = Int(key), (2...99).contains(shot), case .clip(let id, let start) = pick else { return false }
            return !id.isEmpty && id.utf8.count <= 200 && (start.map { $0.isFinite && $0 >= 0 } ?? true)
        }
    }
}

/// The shot length applied to a placement (`Placement.plan`), to a degree. The rules, in order:
///
/// 1. **Only found footage is paced**: a beat slot showing a hunted option. Made beats (maps, graphics,
///    animations), beats with nothing here or no options yet, and gaps are left as they are. A beat
///    set to one shot (`ShotChoice.single`) is left as it is too.
/// 2. **Short shots**: a paced shot under the min is first extended into the uncovered stretch after
///    it, then before it (a stretch too short to be a gap is taken whole; from a gap, only what leaves
///    it at least `Placement.minimumGapUs`). Still short, it is merged into a neighbouring paced beat
///    it touches (the neighbour's shot covers it, `PlacementSlot.covers`), the one that stays within
///    the max, else the shorter; never across a beat boundary the editor set (either beat has a
///    hand pick for any of its shots), and never when its other side borders a gap (the gap's key
///    names it, and a clip chosen for the gap would be lost).
/// 3. **Long shots**: a paced shot over the max is split into `count(_:)` shots, cut as evenly as can
///    be; each cut moves to the start of a word of the cut within `snapUs` of it. The first shot is the
///    beat's pick (or best option); each later shot is the editor's pick for that shot when he made
///    one, else the next-best option not already in this beat and not shown within `nearbyUs` of it.
/// 4. **One clip, several parts**: only when the beat has no second option, a video clip of known
///    length gives later shots from other parts of itself (its other moments first, then further on,
///    then earlier), each part apart from the others.
/// 5. **Honest when short**: with fewer clips than shots, the beat is split into as many shots as it
///    has clips, and each of its slots says how many more it needs (`PlacementSlot.shortOfShots`).
/// 6. **Specific beats are their own**: a v3 beat that names its subject (`PlacementSlot.specific`) is
///    never paced: not extended, merged, split or padded with other options. `Placement.plan` has
///    already put it on its word and kept it within the max.
public enum ShotPacing {
    /// Cuts move to a word that starts this close to where they would fall.
    public static let snapUs: Int64 = 500_000
    /// An option shown this close to a beat (by another beat's shots) is not used again in it.
    public static let nearbyUs: Int64 = 30_000_000
    /// Two parts of one clip are at least this far apart in it, in seconds.
    public static let partSpacing: Double = 1

    /// What the pacing reads besides the slots.
    struct Context {
        var rule: ShotLength
        var words: [EditedWord]
        var voiceoverUs: Int64
        /// A beat's options, best first (`Placement.ranked`).
        var options: (String) -> [GJHuntResult]
        /// The beat's first shot was picked by hand.
        var picked: (String) -> Bool
        var choice: (String) -> ShotChoice?
        /// A beat's speed (`Beat.speed`): which of the rule's ranges paces it.
        var speed: (String) -> Beat.Speed? = { _ in nil }

        /// The rule a slot is paced by: its beat's speed's. A linger beat holds only a moving clip long
        /// enough to fill it; a still, or a shorter clip, is paced as steady.
        func rule(for slot: PlacementSlot) -> ShotLength {
            var speed = slot.beatId.flatMap(speed)
            if speed == .linger, let clip = slot.clip, clip.isStill || (clip.sourceDuration.map { $0 - clip.sourceStart } ?? 0) * 1_000_000 < Double(slot.durationUs) {
                speed = .steady
            }
            return rule.rule(for: speed)
        }
    }

    /// How many shots a stretch of `durationUs` is cut into: the fewest that keep each within the
    /// max, when that leaves each at least the min; else as many as fit at the min (so a stretch just
    /// over the max, but under twice the min, stays one shot).
    public static func count(_ durationUs: Int64, rule: ShotLength) -> Int {
        guard rule.on, rule.maxUs > 0, durationUs > rule.maxUs else { return 1 }
        let fewest = Int((Double(durationUs) / Double(rule.maxUs)).rounded(.up))
        let most = Int(Double(durationUs) / Double(max(1, rule.minUs)))
        return fewest <= most ? fewest : max(1, most)
    }

    /// Where a stretch cut into `pieces` shots is cut: evenly, each cut on the start of a word
    /// within `snapUs` when one is there (and the shots either side stay at least half a second).
    public static func cuts(from startUs: Int64, to endUs: Int64, pieces: Int, words: [EditedWord]) -> [Int64] {
        guard pieces > 1, endUs > startUs else { return [] }
        let starts = words.map(\.startUs).filter { $0 > startUs && $0 < endUs }
        var cuts: [Int64] = [], previous = startUs
        for k in 1..<pieces {
            let ideal = startUs + (endUs - startUs) * Int64(k) / Int64(pieces)
            let room = (previous + snapUs)...(endUs - snapUs)
            let snapped = starts.filter { abs($0 - ideal) <= snapUs && room.contains($0) }.min { abs($0 - ideal) < abs($1 - ideal) }
            let cut = snapped ?? ideal
            cuts.append(cut)
            previous = cut
        }
        return cuts
    }

    /// The beat slots (in order, not overlapping), paced.
    static func apply(_ slots: [PlacementSlot], _ context: Context) -> [PlacementSlot] {
        guard context.rule.on else { return slots }
        let settled = settleShort(slots, context)
        var out: [PlacementSlot] = []
        for (index, slot) in settled.enumerated() {
            guard paced(slot, context), case .footage(let first) = slot.kind, count(slot.durationUs, rule: context.rule(for: slot)) > 1 else { out.append(slot); continue }
            func near(_ other: PlacementSlot) -> Bool { max(other.startUs, slot.startUs) - min(other.endUs, slot.endUs) < nearbyUs }
            let shown = out.filter { $0.beatId != slot.beatId && near($0) } + settled[(index + 1)...].filter(near)
            out += split(slot, first: first, avoiding: Set(shown.compactMap { $0.clip?.clipId }), context)
        }
        return out
    }

    static func paced(_ slot: PlacementSlot, _ context: Context) -> Bool {
        guard let beatId = slot.beatId, case .footage = slot.kind, !slot.specific else { return false }
        return context.choice(beatId)?.single != true
    }

    /// The editor set this beat's shots by hand: its boundaries are his.
    static func handSet(_ beatId: String?, _ context: Context) -> Bool {
        guard let beatId else { return false }
        return context.picked(beatId) || !(context.choice(beatId)?.picks.isEmpty ?? true)
    }

    // MARK: Short shots

    static func settleShort(_ slots: [PlacementSlot], _ context: Context) -> [PlacementSlot] {
        let gapUs = Placement.minimumGapUs
        var list = slots, index = 0
        /// What can be taken from an uncovered stretch of `space`.
        func spare(_ space: Int64) -> Int64 { space <= 0 ? 0 : space < gapUs ? space : max(0, space - gapUs) }
        while index < list.count {
            let slot = list[index]
            let minUs = context.rule(for: slot).minUs
            guard paced(slot, context), slot.durationUs < minUs else { index += 1; continue }
            var need = minUs - slot.durationUs
            let after = spare((index + 1 < list.count ? list[index + 1].startUs : context.voiceoverUs) - slot.endUs)
            list[index].endUs += min(need, after); need -= min(need, after)
            let before = spare(slot.startUs - (index > 0 ? list[index - 1].endUs : 0))
            list[index].startUs -= min(need, before); need -= min(need, before)
            guard need > 0, !handSet(slot.beatId, context) else { index += 1; continue }
            let short = list[index]
            // Its other side: what a merge would leave the neighbour bordering.
            func bordersGap(_ side: Int64) -> Bool { side >= gapUs }
            var candidates: [Int] = []
            if index > 0, list[index - 1].endUs == short.startUs, paced(list[index - 1], context), !handSet(list[index - 1].beatId, context),
               !bordersGap((index + 1 < list.count ? list[index + 1].startUs : context.voiceoverUs) - short.endUs) {
                candidates.append(index - 1)
            }
            if index + 1 < list.count, list[index + 1].startUs == short.endUs, paced(list[index + 1], context), !handSet(list[index + 1].beatId, context),
               !bordersGap(short.startUs - (index > 0 ? list[index - 1].endUs : 0)) {
                candidates.append(index + 1)
            }
            let within = candidates.filter { list[$0].durationUs + short.durationUs <= context.rule(for: list[$0]).maxUs }
            guard let into = (within.isEmpty ? candidates : within).min(by: { list[$0].durationUs < list[$1].durationUs }) else { index += 1; continue }
            list[into].startUs = min(list[into].startUs, short.startUs)
            list[into].endUs = max(list[into].endUs, short.endUs)
            list[into].covers += [short.beatId].compactMap { $0 } + short.covers
            // What is at `index` now (the slot after it, or the merged neighbour) is looked at next.
            list.remove(at: index)
        }
        return list
    }

    // MARK: Long shots

    /// A placed clip or an option as a shot: its clip and, when it is an indexed shot, which.
    static func key(_ placed: PlacedClip) -> String { placed.shotId.map { placed.clipId + "#" + $0 } ?? placed.clipId }
    static func key(_ option: GJHuntResult) -> String { option.optionKey }

    static func split(_ slot: PlacementSlot, first: PlacedClip, avoiding shown: Set<String>, _ context: Context) -> [PlacementSlot] {
        guard let beatId = slot.beatId else { return [slot] }
        let wanted = count(slot.durationUs, rule: context.rule(for: slot))
        let options = context.options(beatId)
        let choice = context.choice(beatId)
        // The editor's picks for later shots, reserved first, so no proposal takes their clips.
        var handPicked: [Int: PlacedClip] = [:]
        for shot in 2...max(2, wanted) {
            guard case .clip(let id, let start)? = choice?.pick(shot: shot),
                  let rank = options.firstIndex(where: { $0.answers(clipId: id, sourceStart: start, among: options) }),
                  Self.key(options[rank]) != Self.key(first), !handPicked.values.contains(where: { Self.key($0) == Self.key(options[rank]) }) else { continue }
            var placed = Placement.clip(options[rank], option: rank, options: options.count)
            if let start { placed.sourceStart = max(0, placed.sourceDuration.map { min(start, $0) } ?? start) }
            handPicked[shot] = placed
        }
        // By shot: two shots of one long video are two options (docs/SHOT_LANGUAGE.md).
        var used = Set([Self.key(first)] + handPicked.values.map(Self.key))
        var clips = [first]
        for shot in 2...wanted {
            if let picked = handPicked[shot] { clips.append(picked); continue }
            guard let next = options.indices.first(where: { !used.contains(Self.key(options[$0])) && !shown.contains(options[$0].clip_id) }) else { break }
            used.insert(Self.key(options[next]))
            clips.append(Placement.clip(options[next], option: next, options: options.count))
        }
        // One clip, several parts: only when the beat has no second option.
        if clips.count < wanted, options.count <= 1 {
            let lengthSeconds = Double(slot.durationUs) / Double(wanted) / 1_000_000
            let moments = options.first { $0.clip_id == first.clipId }?.moments.compactMap(\.start) ?? []
            for start in parts(of: first, moments: moments, count: wanted - clips.count, lengthSeconds: lengthSeconds) {
                var part = first
                part.sourceStart = start
                clips.append(part)
            }
        }
        let pieces = clips.count
        let short = max(0, wanted - pieces)
        guard pieces > 1 else {
            var one = slot
            one.shortOfShots = short
            return [one]
        }
        let bounds = [slot.startUs] + cuts(from: slot.startUs, to: slot.endUs, pieces: pieces, words: context.words) + [slot.endUs]
        return clips.enumerated().map { index, clip in
            var piece = slot
            if index > 0 { piece.id = "\(beatId)-shot\(index + 1)"; piece.covers = [] }
            piece.startUs = bounds[index]; piece.endUs = bounds[index + 1]
            piece.kind = .footage(clip)
            piece.shot = index + 1; piece.shots = pieces; piece.shortOfShots = short
            return piece
        }
    }

    /// Where in `clip` up to `count` more parts of `lengthSeconds` start, apart from the part it plays
    /// and from each other: its other moments first, then further into it, then earlier. None for a
    /// still or a clip whose length is not known.
    static func parts(of clip: PlacedClip, moments: [Double], count: Int, lengthSeconds: Double) -> [Double] {
        guard count > 0, !clip.isStill, let duration = clip.sourceDuration, duration > 0, lengthSeconds > 0 else { return [] }
        var taken = [clip.sourceStart]
        func fits(_ start: Double) -> Bool {
            start >= 0 && start + lengthSeconds <= duration + 0.001 && taken.allSatisfy { abs($0 - start) >= lengthSeconds + partSpacing }
        }
        let step = lengthSeconds + partSpacing
        var candidates = moments
        var later = clip.sourceStart + step
        while later + lengthSeconds <= duration + 0.001 { candidates.append(later); later += step }
        var earlier = clip.sourceStart - step
        while earlier >= 0 { candidates.append(earlier); earlier -= step }
        var found: [Double] = []
        for start in candidates where found.count < count && fits(start) {
            taken.append(start); found.append(start)
        }
        return found
    }
}
